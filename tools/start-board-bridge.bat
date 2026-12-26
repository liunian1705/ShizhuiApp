@echo off
chcp 65001 >nul
rem 电脑端桥接服务：手机连电脑的 8090，电脑转发给板端 8080，并负责大屏实时展示
rem SHIZHUI_RECON=auto 时，上传视频会先在电脑做 COLMAP 重建；设为 off 则直接转发上传的 GLB
set BOARD_URL=http://127.0.0.1:8080
set SHIZHUI_RECON=auto
node "%~dp0mock-server.js" 8090
