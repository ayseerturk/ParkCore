# Gate-level timing simülasyonlarının Vivado'nun pulse seçenekleri olmadan ikinci ölçümü.
# scripts/verify_vivado_project.tcl'in ürettiği netlist'ler gerekir.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gate_timing_rerun.ps1
#
# Neden: Vivado her timing simülasyonuna "-pulse_r 0 -pulse_int_r 0 -pulse_e 0 -pulse_int_e 0"
# ekler. Bu seçeneklerle XSim 2022.2, en büyük rezervasyon netlist'inde bazı CARRY4 çıkışlarını,
# bu hücrelerin bütün girişleri bilindiği hâlde yanlış bırakır (docs/management/TOOLCHAIN_NOTES.md).
# Bu betik Vivado'nun yazdığı komutu alır ve yalnızca bu dört seçeneği kaldırır. Netlist, SDF
# gecikmeleri, transport gecikmeleri, testbench ve denetimler aynı kalır. İlk ölçümün yerine
# geçmez: oradaki hatalar raporlanmış olarak kalır.
#
# Son olarak bir negatif kontrol: 5 ns'lik bir clock ile aynı test başarısız olmalıdır.

param([string]$VivadoBin = 'C:\Xilinx\Vivado\2022.2\bin')
$ErrorActionPreference = 'Stop'
$env:NoDefaultCurrentDirectoryInExePath = $null
$root   = Split-Path -Parent $PSScriptRoot
$result = Join-Path $root 'build/gate_timing_rerun.txt'
$script:failures = 0
Set-Content $result '# gate-level timing simulations without the pulse options of Vivado'

function Write-Result($line) { Add-Content $result $line; Write-Output $line }

# Tek bir simülasyonun hataları, denetimleri ve tamamlanması. Hatalar verify_vivado_project.tcl'deki gibi sayılır.
function Measure-Netlist($folder, $snapshot, $extra) {
  $line = @(Get-Content "$folder/elaborate.bat" | Where-Object { $_ -match '^call xelab' })[0]
  $options = $line -replace '^call xelab\s+', '' `
                   -replace '\s-pulse_(int_)?[re] \d+', '' `
                   -replace '--snapshot \S+', "--snapshot $snapshot" `
                   -replace '-log \S+', "$extra -log $snapshot.elab.log"
  if ($options -match 'pulse') { throw "pulse options not removed: $options" }
  $log = "$folder/$snapshot.log"
  if (Test-Path $log) { Remove-Item $log }       # eski bir log hiçbir zaman sonuç sayılmamalı
  Start-Process -WindowStyle Hidden -Wait -WorkingDirectory $folder "$VivadoBin\xelab.bat" $options
  Start-Process -WindowStyle Hidden -Wait -WorkingDirectory $folder "$VivadoBin\xsim.bat" "$snapshot -R -log $snapshot.log"
  $text = if (Test-Path $log) { @(Get-Content $log) } else { @() }
  $checks = '?'
  foreach ($l in $text) { if ($l -match 'CHECKS_EXECUTED: (\d+)') { $checks = $Matches[1] } }
  [pscustomobject]@{
    Completed = @($text -match 'TEST_PASSED: ').Count -eq 1
    Errors    = @($text -match '^(Error|Failure|ERROR|FATAL)|CHECK_FAILED').Count
    Violations = @($text -match 'Timing violation|\$(setup|hold|recovery|removal|width)').Count
    Checks    = $checks
  }
}

foreach ($set in 'sim_gate', 'sim_gate_5x16', 'sim_gate_16x255', 'sim_gate_res', 'sim_gate_res_5x16', 'sim_gate_res_16x255') {
  foreach ($stage in 'synth', 'impl') {
    $r = Measure-Netlist "$root/vivado/core_gate/core_gate.sim/$set/$stage/timing/xsim" 'rerun' ''
    $ok = $r.Completed -and $r.Errors -eq 0
    if (-not $ok) { $script:failures++ }
    Write-Result ("PARKCORE_RESULT: $set $stage timing {0} checks=$($r.Checks) errors=$($r.Errors) violations=$($r.Violations)" -f $(if ($ok) {'PASS'} else {'FAIL'}))
  }
}

$r = Measure-Netlist "$root/vivado/core_gate/core_gate.sim/sim_gate_res_16x255/impl/timing/xsim" 'rerun_fast' '-generic_top "G_PERIOD_PS=5000" -generic_top "G_SKEW_PS=1000"'
$ok = $r.Errors -gt 0
if (-not $ok) { $script:failures++ }
Write-Result ("PARKCORE_RESULT: negative control, 5 ns clock: {0} errors=$($r.Errors) violations=$($r.Violations)" -f $(if ($ok) {'fails as required'} else {'NOT DETECTED'}))
Write-Result "PARKCORE_RESULT: failures $($script:failures)"
exit [int]($script:failures -gt 0)
