@echo off
chcp 65001 >nul
cd /d "%~dp0"
title 安装 Antigravity 汉化自动更新守护插件
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
echo.
pause
