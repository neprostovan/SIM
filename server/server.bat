@echo off
rem Vydelennyj server Physics Sandbox XR na Windows: bez okna, do 30 igrokov.
rem Polozhite ryadom s sandbox.exe i sandbox.pck i zapustite. Ostanovit: zakryt eto okno.
sandbox.exe --headless -- --server --max-players=30 --name=Moj_server
pause
