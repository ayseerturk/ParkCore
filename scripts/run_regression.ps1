<#
.SYNOPSIS
  ParkCore regresyonu: her testbench'i derler, elaborate eder, çalıştırır ve değerlendirir.
.DESCRIPTION
  GHDL şu sırayla aranır: -Ghdl, $env:GHDL, .tools\ghdl-6.0.0\bin\ghdl.exe, PATH. PATH değiştirilmez.
  Çıktılar build/regression altına gider.
  Bir test ancak docs/management/TOOLCHAIN_NOTES.md içindeki bütün ölçütler sağlanırsa geçer.
  Beklenen hata olarak işaretlenmiş testler belirtilen nedenle başarısız olmalıdır.
  Çıkış kodu: her test beklendiği gibi davrandıysa 0, aksi hâlde 1.
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1 -Filter passage
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1 -Boundary
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1 -System
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/run_regression.ps1 -Ghdl D:\ghdl\bin\ghdl.exe
#>
param(
  [string]$Filter = '',
  [int]$WallClockSeconds = 120,
  [switch]$Boundary          # normal testler yerine generic'lerin sınırlarında 80 koşu
  ,[switch]$System           # parkcore_system üzerinde değiştirilmemiş sistem testleri (tb/system_adapter.vhd)
  ,[string]$Ghdl = ''        # ghdl çalıştırılabilir dosyası; boşsa $env:GHDL, .tools, PATH
)
$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $PSScriptRoot
if (-not $Ghdl) { $Ghdl = $env:GHDL }
if (-not $Ghdl) {
  $local = Join-Path $Root '.tools\ghdl-6.0.0\bin\ghdl.exe'
  $onPath = Get-Command ghdl -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if (Test-Path -PathType Leaf $local) { $Ghdl = $local } elseif ($onPath) { $Ghdl = $onPath.Source }
}
$Out  = Join-Path $Root $(if ($Boundary) { 'build\boundary' } elseif ($System) { 'build\system' } else { 'build\regression' })
if (-not $Ghdl -or -not (Test-Path -PathType Leaf $Ghdl)) {
  Write-Host "GHDL not found$(if ($Ghdl) { ": $Ghdl" }). Use -Ghdl <path>, set GHDL, put ghdl on PATH" `
             "or place GHDL 6.0.0 in .tools\ghdl-6.0.0\bin."
  exit 1
}
Write-Host "GHDL: $Ghdl"
New-Item -ItemType Directory -Force -Path $Out | Out-Null

# Bağımlılık sırası
$Sources = @(
  'src\parkcore_pkg.vhd', 'src\tick_generator.vhd', 'src\input_conditioner.vhd',
  'src\passage_fsm.vhd', 'src\occupancy_manager.vhd', 'src\occupancy_status.vhd',
  'src\floor_allocator.vhd', 'src\entry_gate_fsm.vhd', 'src\exit_gate_fsm.vhd',
  'src\fault_manager.vhd', 'src\parkcore_top.vhd',
  'src\entry_sign.vhd', 'src\floor_guidance.vhd', 'src\parkcore_system.vhd',
  'tb\tb_support_pkg.vhd', 'tb\tb_harness_selftest.vhd', 'tb\tb_parkcore_pkg.vhd',
  'tb\tb_tick_generator.vhd', 'tb\tb_input_conditioner.vhd', 'tb\tb_passage_fsm.vhd',
  'tb\tb_passage_chain.vhd', 'tb\tb_occupancy_manager.vhd', 'tb\tb_occupancy_status.vhd',
  'tb\tb_floor_allocator.vhd', 'tb\tb_entry_gate_fsm.vhd', 'tb\tb_exit_gate_fsm.vhd',
  'tb\tb_fault_manager.vhd', 'tb\tb_parkcore_top.vhd', 'tb\tb_assignment.vhd',
  'tb\tb_findings.vhd', 'tb\tb_floor_reservation.vhd', 'tb\tb_capacity.vhd', 'tb\tb_traffic.vhd',
  'tb\tb_parkcore_system.vhd'
)

function New-Test($Name, $Top, $Generics = @(), $FailPattern = '', $WallClock = 0, $StopTime = '1000sec') {
  [pscustomobject]@{ Name = $Name; Top = $Top; Generics = $Generics; FailPattern = $FailPattern
                     WallClock = $WallClock; StopTime = $StopTime }
}

$Tests = @(
  # Betik her tür hatayı tanımalıdır
  New-Test 'selftest_pass'            'tb_harness_selftest' @('-gG_MODE=0')
  New-Test 'selftest_check_error'     'tb_harness_selftest' @('-gG_MODE=1') 'CHECK_FAILED SELF'
  New-Test 'selftest_failure'         'tb_harness_selftest' @('-gG_MODE=2') 'intentional severity failure'
  New-Test 'selftest_no_marker'       'tb_harness_selftest' @('-gG_MODE=3') 'marker found 0 times'
  New-Test 'selftest_hang_sim_time'   'tb_harness_selftest' @('-gG_MODE=4') 'stopped by --stop-time' 0 '1us'
  New-Test 'selftest_hang_wall_clock' 'tb_harness_selftest' @('-gG_MODE=5') 'wall-clock timeout' 5
  New-Test 'selftest_range_error'     'tb_harness_selftest' @('-gG_MODE=6') 'bound check failure'
  New-Test 'selftest_double_marker'   'tb_harness_selftest' @('-gG_MODE=7') 'marker found 2 times'

  # Birim testleri
  New-Test 'pkg_widths'               'tb_parkcore_pkg'
  New-Test 'tick_1khz'                'tb_tick_generator' @('-gG_CLK_HZ=1000')
  New-Test 'tick_5khz'                'tb_tick_generator' @('-gG_CLK_HZ=5000')
  New-Test 'tick_1mhz'                'tb_tick_generator' @('-gG_CLK_HZ=1000000')
  New-Test 'conditioner_1khz_n1'      'tb_input_conditioner' @('-gG_CLK_HZ=1000', '-gG_FILTER_MS=1')
  New-Test 'conditioner_1khz_n5'      'tb_input_conditioner' @('-gG_CLK_HZ=1000', '-gG_FILTER_MS=5')
  New-Test 'conditioner_4khz_n5'      'tb_input_conditioner' @('-gG_CLK_HZ=4000', '-gG_FILTER_MS=5')
  New-Test 'passage_seed1'            'tb_passage_fsm' @('-gG_SEED=1')
  New-Test 'passage_seed2'            'tb_passage_fsm' @('-gG_SEED=2')
  New-Test 'passage_seed3'            'tb_passage_fsm' @('-gG_SEED=3')
  New-Test 'passage_chain'            'tb_passage_chain'
  foreach ($size in @(3, 10), @(1, 1), @(2, 7), @(5, 16), @(16, 255)) {
    $generics = @("-gG_FLOORS=$($size[0])", "-gG_CAPACITY=$($size[1])")
    New-Test "occupancy_$($size[0])x$($size[1])" 'tb_occupancy_manager' $generics
    New-Test "status_$($size[0])x$($size[1])"    'tb_occupancy_status'  $generics
    New-Test "allocator_$($size[0])x$($size[1])" 'tb_floor_allocator'   $generics
    New-Test "reservation_$($size[0])x$($size[1])" 'tb_floor_reservation' $generics
  }
  New-Test 'occupancy_3x10_seed2'     'tb_occupancy_manager' @('-gG_SEED=2')
  foreach ($gate in 'entry', 'exit') {
    New-Test "${gate}_gate_seed1"     "tb_${gate}_gate_fsm" @('-gG_SEED=1')
    New-Test "${gate}_gate_seed2"     "tb_${gate}_gate_fsm" @('-gG_SEED=2')
    New-Test "${gate}_gate_shortest"  "tb_${gate}_gate_fsm" @('-gG_HOLD=1', '-gG_TRAVEL=1')
    New-Test "${gate}_gate_slow_tick" "tb_${gate}_gate_fsm" @('-gG_HOLD=3', '-gG_TRAVEL=6', '-gG_TICK_DIV=3')
  }
  New-Test 'fault_1_floor'            'tb_fault_manager' @('-gG_FLOORS=1')
  New-Test 'fault_3_floors'           'tb_fault_manager' @('-gG_FLOORS=3')
  New-Test 'fault_16_floors'          'tb_fault_manager' @('-gG_FLOORS=16')

  # Sistemin tamamı. IT-14 dışında IT-01 ile IT-18 arası; dalga biçimi rapor kanıtıdır
  New-Test 'system_3x10'              'tb_parkcore_top'
  New-Test 'system_3x10_5khz'         'tb_parkcore_top' @('-gG_CLK_HZ=5000')
  New-Test 'system_1x1'               'tb_parkcore_top' @('-gG_FLOORS=1', '-gG_CAPACITY=1')
  New-Test 'system_2x7'               'tb_parkcore_top' @('-gG_FLOORS=2', '-gG_CAPACITY=7')
  New-Test 'system_5x16'              'tb_parkcore_top' @('-gG_FLOORS=5', '-gG_CAPACITY=16')
  New-Test 'system_16x255'            'tb_parkcore_top' @('-gG_FLOORS=16', '-gG_CAPACITY=255') -StopTime '4000sec'
  # Her gereksinim cümlesi için bir senaryo, PK-008C denetimi için yazıldı
  New-Test 'assignment'               'tb_assignment'
  # F-02 ile F-04 arasındaki bulguların kanıtı (PK-008D)
  New-Test 'findings_seed1'           'tb_findings'
  New-Test 'findings_seed2'           'tb_findings' @('-gG_SEED=2', '-gG_STEPS=60000')
  # IT-14: rastgele trafik. Bir hatayı yeniden üretmek için aynı seed ve boyutla tekrar çalıştırın
  foreach ($seed in 1..5) {
    New-Test "random_3x10_seed$seed"  'tb_parkcore_top' @('-gG_DIRECTED=false', '-gG_RANDOM_STEPS=20000', "-gG_SEED=$seed")
  }
  foreach ($size in @(1, 1), @(2, 7), @(5, 16), @(16, 255)) {
    New-Test "random_$($size[0])x$($size[1])" 'tb_parkcore_top' @("-gG_FLOORS=$($size[0])",
      "-gG_CAPACITY=$($size[1])", '-gG_DIRECTED=false', '-gG_RANDOM_STEPS=10000')
  }

  # Dolu garaj, son boş yer ve öncelikler (F-02); 5 x 20, böylece 1 araç %1'dir
  New-Test 'status_5x20'              'tb_occupancy_status' @('-gG_FLOORS=5', '-gG_CAPACITY=20')
  New-Test 'capacity'                 'tb_capacity'

  # İsteğe bağlı G_RESERVATION_EN modu (F-03): aynı sistem testi, sonra iki modda trafik
  $on = '-gG_RESERVATION=true'
  New-Test 'reservation_seed2'        'tb_floor_reservation' @('-gG_SEED=2', '-gG_STEPS=20000')
  New-Test 'capacity_res'             'tb_capacity' @($on)
  foreach ($size in @(3, 10), @(1, 1), @(2, 7), @(5, 16)) {
    New-Test "system_$($size[0])x$($size[1])_res" 'tb_parkcore_top' @("-gG_FLOORS=$($size[0])",
      "-gG_CAPACITY=$($size[1])", $on, '-gG_RANDOM_STEPS=10000')
  }
  New-Test 'system_16x255_res'        'tb_parkcore_top' @('-gG_FLOORS=16', '-gG_CAPACITY=255', $on) -StopTime '4000sec'
  foreach ($seed in 1..5) {
    New-Test "random_3x10_res_seed$seed" 'tb_parkcore_top' @('-gG_DIRECTED=false', '-gG_RANDOM_STEPS=20000', $on, "-gG_SEED=$seed")
  }
  foreach ($follow in 100, 70) {
    New-Test "traffic_follow$follow"     'tb_traffic' @("-gG_FOLLOW_PERCENT=$follow")
    New-Test "traffic_follow${follow}_res" 'tb_traffic' @("-gG_FOLLOW_PERCENT=$follow", $on)
  }

  # parkcore_system: yalın bir çekirdeğin yanında register'lı çıkışlar, giriş ışığı ve göstergeler
  New-Test 'wrapper_3x10'             'tb_parkcore_system'
  New-Test 'wrapper_3x10_seed2'       'tb_parkcore_system' @('-gG_SEED=2', '-gG_TICK_CLOCKS=2')
  New-Test 'wrapper_3x10_res'         'tb_parkcore_system' @($on)
  foreach ($size in @(5, 16), @(2, 2), @(1, 1), @(16, 255)) {
    foreach ($mode in 'false', 'true') {
      New-Test "wrapper_$($size[0])x$($size[1])$(if ($mode -eq 'true') { '_res' })" 'tb_parkcore_system' @("-gG_FLOORS=$($size[0])",
        "-gG_CAPACITY=$($size[1])", "-gG_RESERVATION=$mode", '-gG_STEPS=1500')
    }
  }

  # Geçersiz generic'ler reddedilmelidir
  New-Test 'reject_clk_not_multiple'  'tb_tick_generator' @('-gG_CLK_HZ=1500') 'must be a multiple of 1000'
  New-Test 'reject_clk_too_low'       'tb_tick_generator' @('-gG_CLK_HZ=999')  'bound check failure|out of range'
  New-Test 'reject_filter_too_long'   'tb_input_conditioner' @('-gG_FILTER_MS=1001') 'bound check failure|out of range'
  foreach ($top in 'occupancy_manager', 'occupancy_status', 'floor_allocator') {
    New-Test "reject_${top}_0_floors"   "tb_$top" @('-gG_FLOORS=0')     'bound check failure|out of range'
    New-Test "reject_${top}_17_floors"  "tb_$top" @('-gG_FLOORS=17')    'bound check failure|out of range'
    New-Test "reject_${top}_capacity_0" "tb_$top" @('-gG_CAPACITY=0')   'bound check failure|out of range'
    New-Test "reject_${top}_capacity_256" "tb_$top" @('-gG_CAPACITY=256') 'bound check failure|out of range'
  }
  foreach ($gate in 'entry', 'exit') {
    New-Test "reject_${gate}_hold_0"    "tb_${gate}_gate_fsm" @('-gG_HOLD=0')       'bound check failure|out of range'
    New-Test "reject_${gate}_travel_60001" "tb_${gate}_gate_fsm" @('-gG_TRAVEL=60001') 'bound check failure|out of range'
  }
  New-Test 'reject_top_0_floors'      'tb_parkcore_top' @('-gG_FLOORS=0')     'bound check failure|out of range'
  New-Test 'reject_top_17_floors'     'tb_parkcore_top' @('-gG_FLOORS=17')    'bound check failure|out of range'
  New-Test 'reject_top_capacity_0'    'tb_parkcore_top' @('-gG_CAPACITY=0')   'bound check failure|out of range'
  New-Test 'reject_top_capacity_256'  'tb_parkcore_top' @('-gG_CAPACITY=256') 'bound check failure|out of range'
  New-Test 'reject_top_filter_0'      'tb_parkcore_top' @('-gG_FILTER=0')     'bound check failure|out of range'
  New-Test 'reject_top_clk'           'tb_parkcore_top' @('-gG_CLK_HZ=1500')  'must be a multiple of 1000'
  New-Test 'reject_fault_17_floors'   'tb_fault_manager' @('-gG_FLOORS=17') 'bound check failure|out of range'

  # Her testbench başarısız olabilmelidir
  New-Test 'forced_pkg'               'tb_parkcore_pkg'      @('-gG_FORCE_FAIL=true') 'CHECK_FAILED FORCED'
  New-Test 'forced_tick'              'tb_tick_generator'    @('-gG_FORCE_FAIL=true') 'CHECK_FAILED FORCED'
  New-Test 'forced_conditioner'       'tb_input_conditioner' @('-gG_FORCE_FAIL=true') 'CHECK_FAILED FORCED'
  New-Test 'forced_passage'           'tb_passage_fsm'       @('-gG_FORCE_FAIL=true') 'CHECK_FAILED FORCED'
  New-Test 'forced_chain'             'tb_passage_chain'     @('-gG_FORCE_FAIL=true') 'CHECK_FAILED FORCED'
  foreach ($top in 'occupancy_manager', 'occupancy_status', 'floor_allocator', 'entry_gate_fsm',
                   'exit_gate_fsm', 'fault_manager', 'parkcore_top', 'assignment',
                   'findings', 'floor_reservation', 'capacity', 'traffic', 'parkcore_system') {
    New-Test "forced_$top"            "tb_$top" @('-gG_FORCE_FAIL=true') 'CHECK_FAILED FORCED'
  }
)

# Normal testlerin kapsamadığı boyutlar: tek kat, kapasite 1, ikinin kuvvetlerinde toplamlar, 16 kat
if ($Boundary) {
  $Tests = foreach ($size in @(1, 10), @(2, 5), @(3, 255), @(8, 255), @(16, 10), @(16, 1), @(1, 255),
                             @(4, 8), @(2, 127), @(2, 128)) {
    $name = "$($size[0])x$($size[1])"
    $generics = @("-gG_FLOORS=$($size[0])", "-gG_CAPACITY=$($size[1])")
    New-Test "occupancy_$name"   'tb_occupancy_manager' $generics
    New-Test "status_$name"      'tb_occupancy_status'  $generics
    New-Test "allocator_$name"   'tb_floor_allocator'   $generics
    New-Test "reservation_$name" 'tb_floor_reservation' $generics
    foreach ($mode in '', '_res') {
      $g = $generics + $(if ($mode) { '-gG_RESERVATION=true' } else { '-gG_RESERVATION=false' })
      New-Test "system_$name$mode" 'tb_parkcore_top' $g -StopTime '4000sec'
      New-Test "random_$name$mode" 'tb_parkcore_top' ($g + '-gG_DIRECTED=false' + '-gG_RANDOM_STEPS=20000') -StopTime '4000sec'
    }
  }
}

# Testbench'lerin kullandığı parkcore_top entity'si bu durumda parkcore_system etrafındaki adaptördür
if ($System) {
  $Tests = @($Tests | Where-Object { -not $_.FailPattern -and
    $_.Top -in 'tb_parkcore_top', 'tb_assignment', 'tb_findings', 'tb_capacity', 'tb_traffic' })
  $rtl = @($Sources | Where-Object { $_ -like 'src\*' })
  $Sources = $rtl + 'src\parkcore_pkg.vhd' + 'tb\system_adapter.vhd' + @($Sources | Where-Object { $_ -match
    'tb_(support_pkg|parkcore_top|assignment|findings|capacity|traffic)' })
}

# GHDL'i bir duvar saati sınırıyla çalıştırır, çıkış kodunu ve birleşik çıktıyı döndürür.
function Invoke-Ghdl([string[]]$Arguments, [int]$Seconds) {
  $info = New-Object System.Diagnostics.ProcessStartInfo
  $info.FileName = $Ghdl
  $info.Arguments = ($Arguments | ForEach-Object { '"' + $_ + '"' }) -join ' '
  $info.WorkingDirectory = $Out
  $info.UseShellExecute = $false
  $info.CreateNoWindow = $true
  $info.RedirectStandardOutput = $true
  $info.RedirectStandardError = $true
  $process = [System.Diagnostics.Process]::Start($info)
  $stdout = $process.StandardOutput.ReadToEndAsync()
  $stderr = $process.StandardError.ReadToEndAsync()
  $finished = $process.WaitForExit($Seconds * 1000)
  if (-not $finished) { $process.Kill() }
  $process.WaitForExit()
  $text = $stdout.Result + $stderr.Result
  if (-not $finished) { $text += "`nharness: wall-clock timeout after $Seconds s`n" }
  [pscustomobject]@{ ExitCode = $process.ExitCode; Finished = $finished; Text = $text }
}

# İhlal edilen geçme ölçütlerinin listesini döndürür; boş liste testin geçtiği anlamına gelir.
function Get-Violations($Run, [string]$Top, [string]$Wave) {
  $violations = @()
  if (-not $Run.Finished)   { $violations += 'wall-clock timeout' }
  if ($Run.ExitCode -ne 0)  { $violations += "exit code $($Run.ExitCode)" }
  $markers = [regex]::Matches($Run.Text, "TEST_PASSED: $Top\b").Count
  if ($markers -ne 1)       { $violations += "marker found $markers times" }
  foreach ($bad in 'assertion error', 'assertion failure', 'report error', 'report failure',
                   'CHECK_FAILED', 'exception raised', 'ghdl:error', 'bound check failure',
                   'stopped by --stop-time') {
    if ($Run.Text.Contains($bad)) { $violations += "log contains '$bad'" }
  }
  if (-not (Test-Path $Wave) -or (Get-Item $Wave).Length -eq 0) { $violations += 'no waveform' }
  return ,$violations
}

Get-ChildItem $Out -File | Where-Object { $_.Extension -in '.log', '.ghw', '.cf', '.txt' } | Remove-Item -Force
$watch = [System.Diagnostics.Stopwatch]::StartNew()

$position = 0
foreach ($source in $Sources) {
  $library = if ($System -and $position++ -lt $rtl.Count) { 'rtl' } else { 'work' }
  $run = Invoke-Ghdl @('-a', '--std=08', '-Wall', "--work=$library", (Join-Path $Root $source)) $WallClockSeconds
  if ($run.ExitCode -ne 0 -or -not $run.Finished) {
    Write-Host "COMPILE FAILED  $source"; Write-Host $run.Text; exit 1
  }
  if ($run.Text.Trim()) { Write-Host "compiler output for ${source}:"; Write-Host $run.Text }
}
Write-Host "Compiled $($Sources.Count) files."

$results = @()
foreach ($test in @($Tests | Where-Object { $_.Name -like "*$Filter*" })) {
  $wave  = Join-Path $Out "$($test.Name).ghw"
  $limit = if ($test.WallClock) { $test.WallClock } else { $WallClockSeconds }

  $elab = Invoke-Ghdl @('-e', '--std=08', $test.Top) $WallClockSeconds
  if ($elab.ExitCode -ne 0 -or -not $elab.Finished) {
    $run = $elab
    $violations = @('elaboration failed')
  } else {
    $arguments = @('-r', '--std=08', $test.Top) + $test.Generics +
                 @('--assert-level=error', "--stop-time=$($test.StopTime)", "--wave=$wave")
    $run = Invoke-Ghdl $arguments $limit
    $violations = Get-Violations $run $test.Top $wave
  }
  [System.IO.File]::WriteAllText((Join-Path $Out "$($test.Name).log"), $run.Text)

  $evidence = $run.Text + "`n" + ($violations -join "`n")
  if ($test.FailPattern) {
    $ok = ($violations.Count -gt 0) -and ($evidence -match $test.FailPattern)
    $label = if ($ok) { 'OK (failed as expected)' } else { 'UNEXPECTED' }
  } else {
    $ok = $violations.Count -eq 0
    $label = if ($ok) { 'PASS' } else { 'FAIL' }
  }
  $checks = if ($run.Text -match 'CHECKS_EXECUTED: (\d+)') { [int]$Matches[1] } else { 0 }
  $results += [pscustomobject]@{ Name = $test.Name; Ok = $ok; Label = $label; Checks = $checks
                                 ExpectFail = [bool]$test.FailPattern }
  Write-Host ('{0,-38} {1,-24} checks={2}' -f $test.Name, $label, $checks)
  if (-not $ok) { Write-Host ('    ' + ($violations -join '; ')); Write-Host $run.Text }
}

$normal   = @($results | Where-Object { -not $_.ExpectFail })
$negative = @($results | Where-Object { $_.ExpectFail })
$bad      = @($results | Where-Object { -not $_.Ok })
$passed   = $bad.Count -eq 0 -and $results.Count -gt 0
$checkSum = ($normal | Measure-Object Checks -Sum).Sum
$summary  = @(
  "Positive tests: $(@($normal | Where-Object { $_.Ok }).Count)/$($normal.Count) passed, $checkSum checks",
  "Negative tests: $(@($negative | Where-Object { $_.Ok }).Count)/$($negative.Count) failed as expected",
  "Elapsed: $([math]::Round($watch.Elapsed.TotalSeconds, 1)) s",
  "REGRESSION $(if ($passed) { 'PASSED' } else { 'FAILED' })"
)
$summary | ForEach-Object { Write-Host $_ }
[System.IO.File]::WriteAllLines((Join-Path $Out 'summary.txt'),
  [string[]](@($results | ForEach-Object { "$($_.Name): $($_.Label), checks=$($_.Checks)" }) + $summary))
if ($passed) { exit 0 } else { exit 1 }
