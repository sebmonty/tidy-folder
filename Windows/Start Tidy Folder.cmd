@echo off
setlocal
title Tidy Folder - Build and test
pushd "%~dp0" || goto unavailable
call ".\build.cmd" test || goto failed
if not exist ".\bin\TidyFolder.exe" goto failed
start "" ".\bin\TidyFolder.exe" || goto failed
popd
exit /b 0

:failed
popd
echo Tidy Folder could not build, pass its tests, or start. See messages above.
pause
exit /b 1

:unavailable
echo Cannot access the Tidy Folder source directory.
pause
exit /b 1
