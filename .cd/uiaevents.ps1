# uiaevents.ps1 -TargetPid <pid> -Seconds <n> -Out <file>: counts the UI Automation structure-changed
# events (what Narrator hears when nodes are added or removed) from one process's windows for n
# seconds, by change type. One line per type plus a total.
param([int]$TargetPid, [int]$Seconds = 60, [string]$Out)
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$A = [System.Windows.Automation.AutomationElement]
$cond = New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $TargetPid)
$wins = $A::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $cond)
$counts = [hashtable]::Synchronized(@{})
$handler = [System.Windows.Automation.StructureChangedEventHandler] {
  param($sender, $e)
  $k = $e.StructureChangeType.ToString()
  if ($counts.ContainsKey($k)) { $counts[$k] += 1 } else { $counts[$k] = 1 }
}
foreach ($w in $wins) {
  [System.Windows.Automation.Automation]::AddStructureChangedEventHandler($w, [System.Windows.Automation.TreeScope]::Subtree, $handler)
}
Start-Sleep -Seconds $Seconds
[System.Windows.Automation.Automation]::RemoveAllEventHandlers()
$lines = @("windows=$($wins.Count) seconds=$Seconds")
$total = 0
foreach ($k in $counts.Keys) { $lines += "$k=$($counts[$k])"; $total += $counts[$k] }
$lines += "total=$total"
$lines | Out-File -Encoding utf8 $Out
$lines -join ' '
