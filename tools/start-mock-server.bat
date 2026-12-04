@echo off
rem 启动电脑端演示数据服务；自动寻找 DevEco 自带的 Node，或使用 PATH 里的 node
setlocal
set PORT=%1

set NODE_EXE=
for %%D in (
  "D:\devco studio\DevEco Studio\tools\node\node.exe"
  "C:\Program Files\Huawei\DevEco Studio\tools\node\node.exe"
  "%LOCALAPPDATA%\Huawei\DevEco Studio\tools\node\node.exe"
) do (
  if exist %%D set NODE_EXE=%%D
)

if "%NODE_EXE%"=="" (
  where node >nul 2>nul
  if errorlevel 1 (
    echo 未找到 Node.js。请安装 Node，或用 DevEco Studio 自带的 node 运行：
    echo   node tools\mock-server.js
    pause
    exit /b 1
  )
  set NODE_EXE=node
)

if "%PORT%"=="" (
  "%NODE_EXE%" "%~dp0mock-server.js"
) else (
  "%NODE_EXE%" "%~dp0mock-server.js" %PORT%
)
pause
