# tb_parkcore_top'u ikinci bir simülatörde (XSim, Vivado 2022.2) çalıştırır:
#   1. RTL ile
#   2. sentezlenmiş netlist ile
# İsteğe bağlı: projenin regresyonu GHDL ile scripts/run_regression.ps1'dir.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/xsim_crosscheck.ps1
param(
  [string]$Vivado = 'C:\Xilinx\Vivado\2022.2\bin',
  [int]$RandomSteps = 20000
)
$root = Split-Path -Parent $PSScriptRoot
$work = Join-Path $root 'build\xsim'
if (-not (Test-Path "$Vivado\vivado.bat")) { Write-Output "Vivado not found in $Vivado"; exit 1 }
New-Item -ItemType Directory -Force $work | Out-Null

$rtl = 'parkcore_pkg', 'tick_generator', 'input_conditioner', 'passage_fsm', 'occupancy_manager',
       'occupancy_status', 'floor_allocator', 'entry_gate_fsm', 'exit_gate_fsm', 'fault_manager',
       'parkcore_top' | ForEach-Object { "../../../src/$_.vhd" }
$tb  = '../../../tb/tb_support_pkg.vhd', '../../../tb/tb_parkcore_top.vhd'
$failed = $false

function Invoke-SystemTest([string]$Name, [string[]]$Files) {
  $dir = Join-Path $work $Name
  if (Test-Path $dir) { Remove-Item -Recurse -Force $dir }
  New-Item -ItemType Directory $dir | Out-Null
  Push-Location $dir
  # Bir seçenek dosyası, çünkü batch sarmalayıcıları argümanları '=' işaretinde böler
  Set-Content -Encoding ascii elab.f "-debug off -L unisim -generic_top G_RANDOM_STEPS=$RandomSteps -s $Name tb_parkcore_top"
  & "$Vivado\xvhdl.bat" -2008 $Files | Out-File -Encoding ascii compile.txt
  $ok = $LASTEXITCODE -eq 0
  if ($ok) { & "$Vivado\xelab.bat" -f elab.f | Out-File -Encoding ascii elaborate.txt; $ok = $LASTEXITCODE -eq 0 }
  if ($ok) {
    # XSim başarısız bir denetimden sonra devam eder; bu yüzden bu betik koşuyu ilk hatada bitirir
    $run = Start-Process "$Vivado\xsim.bat" "$Name -R" -PassThru -WindowStyle Hidden -RedirectStandardOutput simulate.txt
    for ($second = 0; -not $run.HasExited -and $second -lt 600; $second++) {
      Start-Sleep 1
      if (Select-String -Path simulate.txt -Pattern 'CHECK_FAILED' -List) { break }
    }
    if (-not $run.HasExited) { taskkill /T /F /PID $run.Id | Out-Null; $ok = $false; Start-Sleep 1 }
  }
  # Karar log'undur, çıkış kodu değil (D-007 ile aynı fikir)
  $log = if (Test-Path simulate.txt) { Get-Content simulate.txt } else { @() }
  $marker = @($log | Where-Object { $_ -match 'TEST_PASSED: tb_parkcore_top' }).Count
  $errors = @($log | Where-Object { $_ -match '^(Error|Failure|ERROR|FATAL)|CHECK_FAILED' })
  Pop-Location
  $log | Where-Object { $_ -match 'RANDOM seed|CHECKS_EXECUTED' } | Write-Output
  if ($ok -and $marker -eq 1 -and $errors.Count -eq 0) { Write-Output "XSIM $Name PASS" }
  else { $errors | Select-Object -First 1 | Write-Output; Write-Output "XSIM $Name FAIL (see $dir)"; $script:failed = $true }
}

Invoke-SystemTest 'rtl' ($rtl + $tb)

Push-Location $root
$netlist = Join-Path $work 'parkcore_net.vhd'
if (Test-Path $netlist) { Remove-Item $netlist }
# Vivado bu makinede bazen kendi dosyalarından birini okuyamaz (log'da "No error",
# her seferinde başka bir dosya, bkz. TOOLCHAIN_NOTES.md); bu yüzden tekrar deneyebilir.
for ($try = 1; $try -le 5 -and -not (Test-Path $netlist); $try++) {
  & "$Vivado\vivado.bat" -mode batch -nojournal -log build/xsim/netlist.log -source scripts/vivado_netlist.tcl | Out-Null
  Write-Output "Netlist synthesis, attempt ${try}: exit code $LASTEXITCODE"
}
Pop-Location
if (Test-Path $netlist) {
  Invoke-SystemTest 'netlist' ('../../../src/parkcore_pkg.vhd', '../parkcore_net.vhd', '../../../tb/netlist_adapter.vhd' + $tb)
} else { Write-Output 'XSIM netlist FAIL (synthesis, see build/xsim/netlist.log)'; $failed = $true }

if ($failed) { exit 1 }
