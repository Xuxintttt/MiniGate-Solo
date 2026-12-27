#!/bin/zsh
set -eu
echo 'MiniGate Solo  ·  主动恢复'
echo '只有输入本机登录密码，并确认相关网页、软件和子进程全部退出后，才会切回直连。'
exec /usr/bin/python3 -I /Library/MiniGateSolo/release.py
