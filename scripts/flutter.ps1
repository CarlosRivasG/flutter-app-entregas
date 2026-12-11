# No advanced parameters: PowerShell must not consume Flutter --debug or -d.
$FlutterArgs=$args
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
$env:APPDATA=Join-Path $root '.test-artifacts\flutter-profile'
New-Item -ItemType Directory -Force -Path $env:APPDATA | Out-Null
$env:FLUTTER_SUPPRESS_ANALYTICS='true'
$env:CI='true'
if (!$env:ANDROID_HOME) { $env:ANDROID_HOME=Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
if (!$env:JAVA_HOME) {
 $jdk=Get-ChildItem "$env:USERPROFILE\.gradle\jdks" -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '-17-' } | Select-Object -First 1
 if($jdk){$env:JAVA_HOME=$jdk.FullName}
}
if($env:JAVA_HOME){$env:PATH="$env:JAVA_HOME\bin;$env:PATH"}
$flutter=if($env:FLUTTER_HOME){Join-Path $env:FLUTTER_HOME 'bin\flutter.bat'}else{Join-Path $env:USERPROFILE '.local\share\flutter\bin\flutter.bat'}
if(!(Test-Path $flutter)){throw 'Configura FLUTTER_HOME con un SDK Flutter estable instalado.'}
& $flutter --suppress-analytics @FlutterArgs
exit $LASTEXITCODE
