@echo off
chcp 65001 >nul
rem 启动板端算法服务（RK3588 上把 python 换成板端可用的 python3）
python "%~dp0..\board\code\match\server.py" 8080
