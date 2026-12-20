"""git log の出力を、VSCode の Git Graph 拡張に近い表にして表示する。

標準入力は LOG_FORMAT の形式。端末の幅に合わせて切るので折り返さない。
"""
import functools
import os
import subprocess
import sys
import unicodedata
import zlib

# git log --pretty に渡す形式: ハッシュ, 親, 参照名, 作者, メール, 日時, メッセージ
# (%H %P %D %an %ae %ad %s を \x1f 区切り。メッセージは最後)

RESET = "\033[0m"
GRAY = "\033[38;5;244m"
# 自分以外が作者のコミットは、作者とメッセージに色を付ける (人ごとに分ける。選択中の黄色と灰色は避ける)
AUTHOR_COLORS = [f"\033[38;5;{n}m" for n in (180, 110, 108, 139, 174, 73, 103, 144)]
# Git Graph 拡張の既定の色を、主張を抑えるために 7 割の明るさにしたもの (線とラベルで使う)
LANE_COLORS = [f"38;2;{round(r * 0.7)};{round(g * 0.7)};{round(b * 0.7)}" for r, g, b in (
    (0, 133, 217), (217, 0, 143), (0, 217, 10), (217, 133, 0),
    (163, 0, 217), (255, 71, 71), (0, 217, 204), (225, 230, 56))]

# 未コミットの変更を表す行のハッシュと色
UNCOMMITTED, UNCOMMITTED_COLOR = "*", "38;2;128;128;128"

UP, DOWN, LEFT, RIGHT = 1, 2, 4, 8
BOX = {
    UP: "│", DOWN: "│", UP | DOWN: "│",
    LEFT: "─", RIGHT: "─", LEFT | RIGHT: "─",
    UP | LEFT: "╯", UP | RIGHT: "╰", DOWN | LEFT: "╮", DOWN | RIGHT: "╭",
    UP | DOWN | LEFT: "┤", UP | DOWN | RIGHT: "├",
    UP | LEFT | RIGHT: "┴", DOWN | LEFT | RIGHT: "┬",
    UP | DOWN | LEFT | RIGHT: "┼",
}

# 新しい WezTerm が自前で描く枝分かれ用の文字。点と線が行をまたいでつながる
GLYPH_LINES = {
    UP: "\uf5d1", DOWN: "\uf5d1", UP | DOWN: "\uf5d1",
    LEFT: "\uf5d0", RIGHT: "\uf5d0", LEFT | RIGHT: "\uf5d0",
    DOWN | RIGHT: "\uf5d6", DOWN | LEFT: "\uf5d7",
    UP | RIGHT: "\uf5d8", UP | LEFT: "\uf5d9",
    UP | DOWN | RIGHT: "\uf5db", UP | DOWN | LEFT: "\uf5de",
    DOWN | LEFT | RIGHT: "\uf5e0", UP | LEFT | RIGHT: "\uf5e3",
}
# 点は U+F5EE から、つながる向きの順に (塗り, 中抜き) の組で並んでいる
GLYPH_DOTS = [0, RIGHT, LEFT, LEFT | RIGHT, DOWN, UP, UP | DOWN,
              RIGHT | DOWN, LEFT | DOWN, RIGHT | UP, LEFT | UP,
              RIGHT | UP | DOWN, LEFT | UP | DOWN, LEFT | RIGHT | DOWN,
              LEFT | RIGHT | UP, LEFT | RIGHT | UP | DOWN]


def paint(code, text):
    return f"\033[{code}m{text}{RESET}"


def layout(commits, connected):
    """各コミットの行のグラフを [(文字, 色)] の列にする。"""
    lines = GLYPH_LINES if connected else BOX
    lanes = []  # 列ごとの (次に来るはずのハッシュ, 色)。空きは None
    next_color = 0
    rows = []

    def free_slot(used):
        for i, lane in enumerate(lanes):
            if lane is None and i not in used:
                return i
        lanes.append(None)
        return len(lanes) - 1

    def new_color():
        nonlocal next_color
        next_color += 1
        return LANE_COLORS[(next_color - 1) % len(LANE_COLORS)]

    for commit in commits:
        waiting = [i for i, l in enumerate(lanes) if l and l[0] == commit["hash"]]
        pseudo = commit["hash"] == UNCOMMITTED
        col = waiting[0] if waiting else free_slot(())
        inherited = next((lanes[i][1] for i in waiting
                          if lanes[i][1] != UNCOMMITTED_COLOR), None)
        color = UNCOMMITTED_COLOR if pseudo else inherited or new_color()
        before = list(lanes)

        # links: この行でコミットと横線でつなぐ列 -> (上下の向き, 色)
        links = {}
        for i in waiting[1:]:
            links[i] = (UP, lanes[i][1])
            lanes[i] = None

        parents = commit["parents"]
        lanes[col] = (parents[0], color) if parents else None
        for parent in parents[1:]:
            found = next((i for i, l in enumerate(lanes)
                          if l and l[0] == parent and i != col
                          and l[1] != UNCOMMITTED_COLOR), None)
            if found is not None:
                links[found] = (UP | DOWN, lanes[found][1])
                continue
            slot = free_slot(set(links) | {col})
            lanes[slot] = (parent, new_color())
            links[slot] = (DOWN, lanes[slot][1])

        width = max(len(before), len(lanes))
        cells = [(" ", None)] * (width * 2)
        for i in range(width):
            old = before[i] if i < len(before) else None
            new = lanes[i] if i < len(lanes) else None
            if old and new and i != col and i not in links:
                cells[i * 2] = (lines[UP | DOWN], old[1])

        for target, (vertical, link_color) in links.items():
            step = 1 if target > col else -1
            toward_col = LEFT if step > 0 else RIGHT
            corner = lines[vertical | toward_col]
            if any((other - target) * step > 0 for other in links):
                # 繋がる線用の文字には十字がないので、その場合は角のままにする
                corner = lines.get(vertical | LEFT | RIGHT, corner)
            cells[target * 2] = (corner, link_color)
            for x in range(col * 2 + step, target * 2, step):
                if cells[x][0] in (" ", lines[LEFT]):
                    cells[x] = (lines[LEFT], link_color)

        mark = ("◉" if commit["is_head"]
                else "○" if pseudo or len(parents) > 1 else "●")
        if connected:
            around = (UP if waiting else 0) | (DOWN if parents else 0)
            for target in links:
                around |= RIGHT if target > col else LEFT
            hollow = commit["is_head"] or pseudo
            mark = chr(0xF5EE + GLYPH_DOTS.index(around) * 2 + hollow)
        cells[col * 2] = (mark, color)

        while cells and cells[-1][0] == " ":
            cells.pop()
        while lanes and lanes[-1] is None:
            lanes.pop()
        rows.append((cells, color))
    return rows


def char_width(ch):
    if unicodedata.combining(ch) or ch in "\u200d\ufe0f":
        return 0
    return 2 if unicodedata.east_asian_width(ch) in "WF" else 1


def text_width(text):
    return sum(map(char_width, text))


def fit(text, width):
    """表示幅 width ちょうどに切る、または空白で埋める。"""
    if text_width(text) <= width:
        return text + " " * (width - text_width(text))
    if width <= 0:
        return ""
    out, used = "", 0
    for ch in text:
        if used + char_width(ch) > width - 1:
            break
        out += ch
        used += char_width(ch)
    return out + "…" + " " * (width - used - 1)


# ラベル: 線の色で塗りつぶした角丸 (記号は Nerd Font / Powerline)
BRANCH_ICON, TAG_ICON = "\ue0a0", "\uf02b"
CAP_LEFT, CAP_RIGHT = "\ue0b6", "\ue0b4"
# チェックアウト中のブランチは白地にして目立たせる
CURRENT_COLOR, CURRENT_ICON = "38;2;255;255;255", "\u2714"
# lazygit で選択中のブランチは黄色にする
SELECTED_COLOR, SELECTED_ICON = "38;2;255;215;0", "\u25b6"
# 選択中のブランチと対応する追跡先 (またはローカル) の目印
PAIR_ICON = "\uf0ec"
# 現在のブランチの追跡先。現在のブランチと同じ白地にして、対応が分かるようにする
CURRENT_PAIR_ICON = "\uf07e"  # 区別のための目印で、表示はしない
# リモートのラベルは、左に雲を付けて縦棒で区切る (手元のブランチには印を付けない)
CLOUD_ICON = "\U000f015f"
CLOUD_SEPARATOR = "\u2503"  # 太い縦棒 (雲は後ろに空白があると大きく描かれる)
# "origin/" の部分。見た目はブランチ名と同じ (23 はリモートの判定に使う目印)
REMOTE_PREFIX = "22;23"
WORKTREE_ICON = "\U000f0339"  # 別のワークツリーでチェックアウト中のブランチ
LABEL = "22"  # ラベル名は太字にしない
# 差の件数はラベルの外の右隣に出す (背景色: ↑ は緑, ↓ は赤)
TRACK_STYLES = {"\u2191": "48;5;120;38;5;16;1", "\u2193": "48;5;210;38;5;16;1"}
REMOTE = "22;3"
DIVIDER = "22"


def text_on(color):
    """塗り色の上の文字色。白と黄色のラベルは黒、線の色のラベルは常に白にする。"""
    return "38;5;16" if color in (CURRENT_COLOR, SELECTED_COLOR) else "38;5;231"


def upstreams():
    """追跡先のあるローカルブランチを {参照名: (追跡先, 差の表示)} で返す。"""
    result = subprocess.run(
        ["git", "for-each-ref",
         "--format=%(refname)%09%(upstream)%09%(upstream:track,nobracket)",
         "refs/heads"], capture_output=True, text=True, errors="replace")
    found = {}
    for line in result.stdout.splitlines():
        name, upstream, track = line.split("\t")
        if upstream:
            track = track.replace("ahead ", "\u2191").replace("behind ", "\u2193")
            found[name] = (upstream, track.replace(",", ""))
    return found


@functools.lru_cache(maxsize=None)
def worktree_branches():
    """いずれかのワークツリーでチェックアウトしているブランチ名。"""
    result = subprocess.run(
        ["git", "for-each-ref",
         "--format=%(if)%(worktreepath)%(then)%(refname)%(end)", "refs/heads"],
        capture_output=True, text=True, errors="replace")
    return {line[len("refs/heads/"):] for line in result.stdout.splitlines() if line}


@functools.lru_cache(maxsize=None)
def current_branch():
    """チェックアウト中のブランチの参照名。detached HEAD なら空。"""
    result = subprocess.run(["git", "symbolic-ref", "-q", "HEAD"],
                            capture_output=True, text=True, errors="replace")
    return result.stdout.strip()


def partners(selected, tracking):
    """選択中の参照と対応する参照名の集合。"""
    if selected in tracking:
        return {tracking[selected][0]}
    return {name for name, (upstream, _) in tracking.items() if upstream == selected}


def labels(refs, selected, tracking):
    """参照名を [(アイコン, [(文字列, 色)])] にする。

    同名のリモートはローカルのラベルにまとめる。
    """
    head, local, remote, others = None, [], [], []
    paired = partners(selected, tracking)
    chosen = None  # 選択中の参照の短い名前
    for ref in filter(None, refs.split(", ")):
        if ref.replace("HEAD -> ", "").replace("tag: ", "") == selected:
            chosen = selected.split("/", 2)[-1]

        if ref.startswith("HEAD -> refs/heads/"):
            head = ref[len("HEAD -> refs/heads/"):]
            local.insert(0, head)
        elif ref.startswith("tag: refs/tags/"):
            others.append((TAG_ICON, ref[len("tag: refs/tags/"):]))
        elif ref.startswith("refs/heads/"):
            local.append(ref[len("refs/heads/"):])
        elif ref.startswith("refs/remotes/") and not ref.endswith("/HEAD"):
            remote.append(ref[len("refs/remotes/"):])
        elif ref in ("HEAD", "refs/stash"):
            others.append((BRANCH_ICON, ref.replace("refs/", "")))

    result = []
    for name in local:
        parts = [(f" {name}", LABEL)]
        same = [r for r in remote if r.split("/", 1)[1] == name]
        is_chosen = selected == f"refs/heads/{name}" or any(
            selected == f"refs/remotes/{r}" for r in same)
        for r in same:
            remote.remove(r)
            parts += [(" │", DIVIDER), (f" {r.split('/', 1)[0]}", REMOTE)]
        track = tracking.get(f"refs/heads/{name}", ("", ""))[1]
        if track:
            parts += [(count, TRACK_STYLES[count[0]])
                      for count in track.split() if count[0] in TRACK_STYLES]
        if name == head:
            result.append((CURRENT_ICON, parts))
        else:
            in_worktree = name in worktree_branches()
            marked = (SELECTED_ICON if is_chosen
                      else PAIR_ICON if f"refs/heads/{name}" in paired else None)
            if marked and in_worktree:
                # ▶ や ⇄ を付けるときは、名前の前にワークツリーの印を残す
                parts[0] = (f" {WORKTREE_ICON} {name}", LABEL)
            default = WORKTREE_ICON if in_worktree else BRANCH_ICON
            result.append((marked or default, parts))
    current_upstream = tracking.get(current_branch(), ("", ""))[0]
    for r in remote:
        ref = f"refs/remotes/{r}"
        prefix, name = r.split("/", 1)
        icon = (SELECTED_ICON if r == chosen
                else PAIR_ICON if ref in paired
                else CURRENT_PAIR_ICON if ref == current_upstream
                else BRANCH_ICON)
        result.append((icon, [(f"{prefix}/", REMOTE_PREFIX), (name, LABEL)]))
    result += [(SELECTED_ICON if t == chosen else icon,
                [(f" {t}", LABEL)]) for icon, t in others]
    return result


def description(commit, color, width, selected, tracking):
    """ラベルとメッセージを幅 width に収める。

    返すのは (表示する文字列, メッセージの開始桁, メッセージの桁数)。
    """
    out, used = "", 0
    if commit["is_head"] and width >= 2:
        out, used = paint(color + ";1", "○") + " ", 2
    items = labels(commit["refs"], selected, tracking)
    # 選択中と現在のラベルは、幅が足りなくても残るよう先頭に置く
    items.sort(key=lambda item: item[0] not in (
        SELECTED_ICON, CURRENT_ICON, PAIR_ICON, CURRENT_PAIR_ICON))
    # 現在のブランチを選んでいるときは、アイコンは ✔ のまま色を黄色にする
    current_selected = f"HEAD -> {selected}" in commit["refs"].split(", ")
    is_selected = current_selected or any(
        icon == SELECTED_ICON for icon, _ in items)
    for icon, parts in items:
        # 左の丸み + アイコン + 名前 + 右の丸み
        # 差の件数は、それぞれに左右の丸みが付く (間の空白はなし)
        size = 3 + sum(text_width(text) + 2 * (style in TRACK_STYLES.values())
                       for text, style in parts)
        is_remote = parts[0][1] == REMOTE_PREFIX
        marker = icon if icon in (SELECTED_ICON, PAIR_ICON) else ""
        # 手元のブランチ (選択中などの印がないもの) は、名前だけにする
        plain = not is_remote and icon == BRANCH_ICON
        if is_remote:
            size += 1 + text_width(CLOUD_SEPARATOR) + (2 if marker else 0)
        elif plain:
            size -= 2  # 印と、その後ろの空白の分
        if used + size + 1 > width:
            break
        base = {CURRENT_ICON: CURRENT_COLOR,
                CURRENT_PAIR_ICON: CURRENT_COLOR,
                SELECTED_ICON: SELECTED_COLOR,
                PAIR_ICON: SELECTED_COLOR}.get(icon, color)
        if icon == CURRENT_ICON and current_selected:
            base = SELECTED_COLOR
        fill = base.replace("38;", "48;", 1) + ";" + text_on(base)
        out += paint(base, CAP_LEFT)
        if is_remote:
            out += paint(fill, CLOUD_ICON + " ")
            # 縦棒は背景色。反転すると、文字は表示先の背景色、地はラベルの色になる
            out += paint("7;" + base, CLOUD_SEPARATOR)
            if marker:
                out += paint(fill, f"{marker} ")
        elif plain:
            parts = [(parts[0][0].lstrip(), parts[0][1])] + parts[1:]
        else:
            out += paint(fill, f"{icon}")
        outside = [p for p in parts if p[1] in TRACK_STYLES.values()]
        out += "".join(paint(f"{fill};{style}", text)
                       for text, style in parts if (text, style) not in outside)
        out += paint(base, CAP_RIGHT)
        for text, style in outside:
            edge = "38;5;" + style.split(";")[2]  # 背景色と同じ色の丸み
            out += paint(edge, CAP_LEFT) + paint(style, text) + paint(edge, CAP_RIGHT)
        out += " "
        used += size + 1
    subject = fit(commit["subject"], width - used)
    length = text_width(subject.rstrip())
    if is_selected:
        subject = paint(SELECTED_COLOR, subject)
    elif commit["author_color"] and len(commit["parents"]) < 2:
        subject = commit["author_color"] + subject + RESET
    elif len(commit["parents"]) > 1:
        subject = GRAY + subject + RESET
    return out + subject, used, length


def count_changes():
    """未コミットの変更があるファイル数。"""
    result = subprocess.run(
        ["git", "--no-optional-locks", "status", "--porcelain",
         "--untracked-files=all"], capture_output=True)
    return len(result.stdout.splitlines()) if result.returncode == 0 else 0


def my_email():
    """自分かどうかの判定に使うメールアドレス。設定がなければ空。"""
    result = subprocess.run(["git", "config", "user.email"],
                            capture_output=True, text=True, errors="replace")
    return result.stdout.strip().lower()


def author_color(email):
    """同じ人はいつも同じ色にする (人数が多いと重なることはある)。"""
    return AUTHOR_COLORS[zlib.crc32(email.encode()) % len(AUTHOR_COLORS)]


def terminal_width():
    try:
        return os.get_terminal_size(sys.stdout.fileno()).columns
    except OSError:
        return int(os.environ.get("COLUMNS") or 120)


def main():
    head = sys.argv[1] if len(sys.argv) > 1 else ""
    selected = sys.argv[2] if len(sys.argv) > 2 else ""
    commits = []
    for line in sys.stdin.buffer:
        fields = line.decode("utf-8", "replace").rstrip("\n").split("\x1f", 6)
        if len(fields) != 7:
            continue
        full_hash, parents, refs, author, email, date, subject = fields
        commits.append({
            "hash": full_hash, "parents": parents.split(), "refs": refs,
            "author": author, "email": email.lower(), "date": date,
            "subject": "".join(c if c.isprintable() else " " for c in subject),
            "is_head": full_hash == head,
        })
    if not commits:
        return

    # HEAD が一覧にあるときだけ、先頭に未コミットの行を足す
    if any(c["is_head"] for c in commits):
        changes = count_changes()
        if changes:
            commits.insert(0, {
                "hash": UNCOMMITTED, "parents": [head], "refs": "",
                "author": "", "email": "", "date": "", "is_head": False,
                "subject": f"Uncommitted Changes ({changes})",
            })

    tracking = upstreams()
    me = my_email()
    rows = layout(commits, bool(os.environ.get("GIT_GRAPH_CONNECTED")))
    width = terminal_width() - 1
    graph_width = min(max(len(cells) for cells, _ in rows), max(width // 3, 2))

    # 幅が狭いときは右の列から省く
    columns = [("date", 16, GRAY), ("author", 10, GRAY), ("short", 8, GRAY)]
    while columns and width - graph_width - 2 - sum(w + 2 for _, w, _ in columns) < 40:
        columns.pop()
    desc_width = max(width - graph_width - 2 - sum(w + 2 for _, w, _ in columns), 1)

    lines, info = [], []
    for commit, (cells, color) in zip(commits, rows):
        commit["short"] = "" if commit["hash"] == UNCOMMITTED else commit["hash"][:8]
        graph = "".join(paint(c, ch) if c else ch for ch, c in cells[:graph_width])
        graph += " " * (graph_width - len(cells[:graph_width]))
        other = me and commit["email"] and commit["email"] != me
        commit["author_color"] = author_color(commit["email"]) if other else None
        tail = "".join(
            f"  {commit['author_color'] if other and key == 'author' else style}{fit(commit[key], w)}{RESET}"
            for key, w, style in columns)
        text, start, length = description(commit, color, desc_width, selected, tracking)
        lines.append(f"{graph}  {text}{tail}")
        info.append(f"{commit['hash']}\t{graph_width + 2 + start}\t{length}\n")

    # 指定があれば、行ごとのハッシュとメッセージの位置を書き出す (nvim が使う)
    info_path = os.environ.get("GIT_GRAPH_INFO")
    if info_path:
        with open(info_path + ".tmp", "w") as file:
            file.writelines(info)
        os.replace(info_path + ".tmp", info_path)
    print("\n".join(lines))


if __name__ == "__main__":
    try:
        main()
        sys.stdout.flush()
    except BrokenPipeError:
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
