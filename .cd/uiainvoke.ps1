# uiainvoke.ps1 -TargetPid <pid> -Name <exact name> -Out <file>: presses (UI Automation Invoke, what
# Narrator does on Enter / Space) the first element of that process with that name, then lists the
# menus and menu items the process shows, so the press can be seen to have fired.
param([int]$TargetPid, [string]$Name, [string]$Out)
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$A = [System.Windows.Automation.AutomationElement]
$P = [System.Windows.Automation.PropertyCondition]
$and = New-Object System.Windows.Automation.AndCondition(
  (New-Object $P($A::ProcessIdProperty, $TargetPid)),
  (New-Object $P($A::NameProperty, $Name)))
$lines = @()
$el = $A::RootElement.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $and)
if ($null -eq $el) {
  $lines += "no element named '$Name'"
} else {
  $lines += "found $($el.Current.ControlType.ProgrammaticName) '$($el.Current.Name)'"
  $pattern = $null
  if ($el.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$pattern)) {
    $pattern.Invoke(); $lines += "invoked"
  } else { $lines += "no InvokePattern" }
}
Start-Sleep -Seconds 3
$menuCond = New-Object System.Windows.Automation.OrCondition(
  (New-Object $P($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Menu)),
  (New-Object $P($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::MenuItem)))
$pidCond = New-Object $P($A::ProcessIdProperty, $TargetPid)
$menus = $A::RootElement.FindAll([System.Windows.Automation.TreeScope]::Descendants,
  (New-Object System.Windows.Automation.AndCondition($pidCond, $menuCond)))
$lines += "menus and menu items after: $($menus.Count)"
foreach ($m in $menus) { $lines += "  $($m.Current.ControlType.ProgrammaticName) '$($m.Current.Name)'" }
$lines | Out-File -Encoding utf8 $Out
$lines -join "`n"
