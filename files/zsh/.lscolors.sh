#!/bin/sh
# Theme-adaptive ANSI 16-color LS_COLORS (renders crisply in both Tokyo Night Dark and Light)
export LS_COLORS='\
rs=0:di=1;34:ln=36:mh=00:pi=33:so=35:do=35:bd=1;33:cd=1;33:or=1;31:mi=1;31:su=37;41:sg=30;43:ca=30;41:tw=30;42:ow=34;42:st=37;44:ex=1;32:\
*README=1;33:*README.md=1;33:*LICENSE=1;33:*CHANGELOG.md=1;33:*AGENTS.md=1;33:*CLAUDE.md=1;33:\
*.md=33:*.mdx=33:*.rst=33:*.org=33:*.adoc=33:*.tex=33:\
*.json=33:*.jsonl=33:*.yaml=33:*.yml=33:*.toml=33:*.ini=33:*.env=33:*.xml=33:*.csv=33:*.sql=33:\
*.go=36:*.rs=36:*.c=36:*.cpp=36:*.cc=36:*.h=36:*.hpp=36:*.ts=36:*.tsx=36:*.js=36:*.jsx=36:*.mjs=36:*.lua=36:*.zig=36:*.java=36:*.kt=36:*.swift=36:*.cs=36:*.dart=36:*.php=36:*.vim=36:\
*.py=32:*.rb=32:*.sh=32:*.bash=32:*.zsh=32:*.fish=32:*.pl=32:*Makefile=32:*Dockerfile=32:*.nix=32:\
*.html=35:*.htm=35:*.css=35:*.scss=35:*.sass=35:*.svg=35:*.png=35:*.jpg=35:*.jpeg=35:*.gif=35:*.webp=35:*.ico=35:*.pdf=35:*.mp4=35:*.mp3=35:*.wav=35:*.flac=35:*.mkv=35:\
*.zip=31:*.tar=31:*.gz=31:*.tgz=31:*.bz2=31:*.xz=31:*.zst=31:*.7z=31:*.rar=31:*.deb=31:*.rpm=31:*.apk=31:*.jar=31:\
*.lock=90:*lockfile=90:*.log=90:*.tmp=90:*.bak=90:*.swp=90:*.swo=90:*.pyc=90:*.o=90:*.a=90:*.so=90:*.dll=90:*.dylib=90:*.zwc=90:*.gitignore=90:*.gitattributes=90:*.dockerignore=90:*.DS_Store=90:'
