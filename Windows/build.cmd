@echo off
setlocal
pushd "%~dp0" || exit /b 1
set "CSC=%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" set "CSC=%SystemRoot%\Microsoft.NET\Framework\v4.0.30319\csc.exe"
if not exist "%CSC%" (
    echo .NET Framework 4.x compiler not found.
    goto fail
)
if not exist bin mkdir bin
set "FLAGS=/nologo /noconfig /nostdlib+ /warn:4 /optimize+ /platform:anycpu /r:mscorlib.dll /r:System.dll /r:System.Core.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll /r:System.Runtime.Serialization.dll /r:System.Xml.dll"
set "CORE=Disk.cs Journal.cs Scan.cs Models.cs Duplicates.cs"
"%CSC%" %FLAGS% /target:winexe /win32icon:"TidyFolder.ico" /out:bin\TidyFolder.exe %CORE% Recycle.cs Desktop.cs || goto fail
if /i "%~1"=="test" (
    "%CSC%" %FLAGS% /target:exe /out:bin\FixtureTests.exe %CORE% FixtureTests.cs || goto fail
    "bin\FixtureTests.exe" || goto fail
)
popd
exit /b 0
:fail
popd
exit /b 1
