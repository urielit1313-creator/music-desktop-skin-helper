' Starts the MusicSkin helper hidden (no window). Also run every 5 minutes by a Windows task (the watchdog):
' if the helper is already running it does nothing, so it costs nothing while all is well.
' (Asks Windows for the process instead of calling the helper: a call to a helper that is down takes ~5 s to fail.)
On Error Resume Next
Set wmi = GetObject("winmgmts:\\.\root\cimv2")
If Err.Number = 0 Then
  Set ps = wmi.ExecQuery("SELECT ProcessId FROM Win32_Process WHERE Name='powershell.exe' AND CommandLine LIKE '%musicskin-helper.ps1%'")
  If Err.Number = 0 Then
    If ps.Count > 0 Then WScript.Quit 0
  End If
End If
Err.Clear
On Error GoTo 0
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
CreateObject("WScript.Shell").Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\musicskin-helper.ps1""", 0, False