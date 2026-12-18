#!/usr/bin/env bash
# Lua 5.3 檢查：裝 lua5.3，跑 check.lua（luac5.3 -p 全部 .lua，加上一個發佈 tag 之後新增呼叫的 SDK 規則）。
# CI-master、CI-dev（推 master）的 lua job 與手動執行的 Lua-check 共用。需要完整歷史（checkout 的 fetch-depth: 0）。
set -euo pipefail
sudo apt-get update -qq
sudo apt-get install -y -qq lua5.3
# SDK 規則只看上一個發佈 tag 之後新增的呼叫；找不到 tag 時從第一個提交起算
base=$(git describe --tags --abbrev=0 --exclude 'auto-release*' "${GITHUB_SHA}^" 2>/dev/null || git rev-list --max-parents=0 HEAD | tail -n 1)
echo "比較起點：$base"
lua5.3 .claude/skills/pre-push-check/check.lua "$base"
