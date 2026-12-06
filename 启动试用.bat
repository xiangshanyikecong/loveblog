@echo off
rem 恋爱记本地试用一键启动：后端(API) + 前端(Web)
rem 演示账号：admin/admin（PartnerA）、partner/partner（PartnerB）
chcp 65001 >nul
title 恋爱记本地环境

echo [1/2] 启动后端 API (http://localhost:8000) ...
start "恋爱记-后端" cmd /k "cd /d "%~dp0server" && .venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8000"

echo [2/2] 启动前端 Web (http://localhost:5173) ...
start "恋爱记-前端" cmd /k "cd /d "%~dp0web" && npm run dev"

rem 打开浏览器前先确认 Vite 已在监听：固定等 6 秒时，慢启动的机器上浏览器会先吃到连接错误。
rem 每 2 秒探测一次，最多约 60 秒；系统没有 curl 时退回原来的固定延时。
echo 等待前端就绪 http://localhost:5173/ ...
where curl >nul 2>nul
if errorlevel 1 goto open_browser
set "tries=0"
:wait_frontend
curl -s -f -o nul --max-time 2 http://localhost:5173/ >nul 2>nul && goto open_browser
timeout /t 2 >nul
set /a tries+=1
if %tries% lss 30 goto wait_frontend
echo 前端 60 秒内仍未就绪，请查看「恋爱记-前端」窗口的报错后手动打开。
:open_browser
start http://localhost:5173/
echo 完成！浏览器应已打开 http://localhost:5173/  （关闭弹出的两个命令行窗口即可停止）
pause
