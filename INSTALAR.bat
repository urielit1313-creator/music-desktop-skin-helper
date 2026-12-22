@echo off
chcp 65001 >nul
title Music Desktop Skin - Instalador del ayudante
cls
echo.
echo  ============================================================
echo    MUSIC DESKTOP SKIN  -  Instalador del ayudante
echo  ============================================================
echo.
echo   Se hace UNA sola vez y tarda segundos:
echo.
echo    1. El ayudante: conecta el fondo con tu Spotify
echo       (letras, lista, controles y la cancion que suena).
echo    2. Los videos HD se descargan solos en segundo plano:
echo       yt-dlp (busca el video oficial) y FFmpeg (imagen nitida).
echo       Programas gratuitos y conocidos, desde sus paginas oficiales.
echo.
echo   Todo se queda en tu PC. No se envian tus datos a ningun lado.
echo.
echo  ------------------------------------------------------------
echo.

rem --- opened from inside the zip without extracting: the other files are not next to this one
if not exist "%~dp0musicskin-helper.ps1" (
  echo   [!] Primero tienes que EXTRAER el zip.
  echo.
  echo       Cierra esta ventana. Ve a Descargas, clic derecho a
  echo       MusicSkinHelper.zip  ^>  Extraer todo  ^>  Extraer.
  echo       Luego abre INSTALAR.bat desde la carpeta extraida.
  echo.
  pause
  exit /b 1
)

set "DEST=%LOCALAPPDATA%\MusicSkin\helper"

echo   [1/3] Copiando el ayudante...
powershell -NoProfile -Command "Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*-File*musicskin-helper.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }" >nul 2>nul
if not exist "%DEST%" mkdir "%DEST%"
copy /y "%~dp0*.ps1" "%DEST%\" >nul
copy /y "%~dp0*.html" "%DEST%\" >nul
copy /y "%~dp0*.vbs" "%DEST%\" >nul
if not exist "%DEST%\musicskin-helper.ps1" (
  echo         [!] No se pudo copiar. Vuelve a extraer el zip e intenta otra vez.
  pause
  exit /b 1
)
echo         OK

echo   [2/3] Encendiendo el ayudante y haciendo que arranque con Windows...
set "LNK=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\MusicSkin Helper.lnk"
powershell -NoProfile -Command "$s=(New-Object -ComObject WScript.Shell).CreateShortcut($env:LNK); $s.TargetPath='wscript.exe'; $s.Arguments='\"' + $env:DEST + '\start-helper.vbs\"'; $s.WorkingDirectory=$env:DEST; $s.Save()" >nul 2>nul
wscript.exe "%DEST%\start-helper.vbs"
powershell -NoProfile -Command "for($i=0;$i -lt 30;$i++){ try { if((Invoke-RestMethod http://localhost:47800/status -TimeoutSec 2).ok){ exit 0 } } catch {}; Start-Sleep 1 }; exit 1" >nul 2>nul
if errorlevel 1 (
  echo         [!] El ayudante no respondio. Reinicia la PC: arranca solo al encender.
) else (
  echo         OK. Ya funcionan las letras, la lista y los controles.
)

echo   [3/3] Videos HD: descargando en segundo plano...
rem the helper starts this too when something is missing; it has its own lock, so it never runs twice
powershell -NoProfile -Command "Start-Process powershell.exe -WindowStyle Hidden -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',('\"' + $env:DEST + '\setup-tools.ps1\"'))" >nul 2>nul
echo         Tarda 1 o 2 minutos. Veras el avance arriba de tu fondo,
echo         y puedes cerrar esta ventana: sigue solo.

rem --- the helper reads the Spotify app for PC (not the web page)
set "SPOT="
if exist "%APPDATA%\Spotify\Spotify.exe" set "SPOT=1"
powershell -NoProfile -Command "if(Get-AppxPackage SpotifyAB.SpotifyMusic){exit 0}else{exit 1}" >nul 2>nul && set "SPOT=1"
echo.
echo  ============================================================
echo    LISTO. Ya puedes cerrar esta ventana.
echo  ============================================================
echo.
echo   - Pon el fondo "Music Desktop Skin" en Wallpaper Engine.
echo   - Abre Spotify y pon una cancion: en segundos salen la letra
echo     y los colores; el video aparece en cuanto terminen de
echo     descargarse los videos HD.
if not defined SPOT (
  echo.
  echo   [!] No encontre la app de Spotify para PC. Instalala desde
  echo       spotify.com/download o Microsoft Store. La pagina web
  echo       de Spotify no funciona con el fondo.
)
echo.
echo   Ya puedes borrar el zip y esta carpeta: el ayudante quedo
echo   instalado en tu PC y arranca solo con Windows.
echo.
pause
exit /b
