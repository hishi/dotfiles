" .httpファイルの色分け(config/http.luaが解釈する書き方が対象)
if exists("b:current_syntax")
  finish
endif

" 本文のJSON
syntax include @httpJson syntax/json.vim
unlet! b:current_syntax
syntax region httpJsonBody start="^\s*[{\[]" end="^\ze###" keepend contains=@httpJson,httpVariable

syntax match httpComment "^\s*\(#\|//\).*$"
syntax match httpName "^\s*\(#\|//\)\s*@name\s\+\S\+"
syntax match httpSeparator "^###.*$"

syntax match httpVarDef "^@[A-Za-z0-9_-]\+" nextgroup=httpVarEquals skipwhite
syntax match httpVarEquals "=" contained

syntax match httpMethod "^\(GET\|POST\|PUT\|PATCH\|DELETE\|HEAD\|OPTIONS\)\>" nextgroup=httpUrl skipwhite
syntax match httpUrl "\S\+" contained contains=httpVariable

syntax match httpHeader "^[A-Za-z][A-Za-z0-9-]*\ze:" nextgroup=httpHeaderColon
syntax match httpHeaderColon ":" contained nextgroup=httpHeaderValue skipwhite
syntax match httpHeaderValue ".*$" contained contains=httpVariable

syntax match httpVariable "{{.\{-}}}" containedin=jsonString

highlight default link httpComment Comment
highlight default link httpName Special
highlight default link httpSeparator Title
highlight default link httpVarDef Identifier
highlight default link httpVarEquals Operator
highlight default link httpMethod Keyword
highlight default link httpUrl Underlined
highlight default link httpHeader Type
highlight default link httpHeaderColon Delimiter
highlight default link httpHeaderValue String
highlight default link httpVariable Constant

let b:current_syntax = "http"
