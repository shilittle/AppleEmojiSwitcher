Option Explicit

Dim shell, fso, appFolder, application
Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")

appFolder = fso.GetParentFolderName(WScript.ScriptFullName)
application = fso.BuildPath(appFolder, "AppleEmojiSwitcher.exe")
shell.CurrentDirectory = appFolder
shell.Run Chr(34) & application & Chr(34), 1, False
