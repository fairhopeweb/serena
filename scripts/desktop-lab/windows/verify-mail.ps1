# Windows PowerShell 5.1, default Examples build. No desktop-wide UIA search or input.
param([Parameter(Mandatory)][string]$MailExe)
$ErrorActionPreference = 'Stop'
$exe = Get-Item -LiteralPath $MailExe
if ($exe.Name -ne 'serena-mail.exe' -or $exe.PSIsContainer) { throw 'Expected serena-mail.exe' }

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public static class MailWindows {
    delegate bool Visitor(IntPtr hwnd, IntPtr data);
    [DllImport("user32.dll")]
    static extern bool EnumThreadWindows(int thread, Visitor visit, IntPtr data);
    [DllImport("user32.dll")]
    static extern int GetWindowThreadProcessId(IntPtr hwnd, out int pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int size);
    [DllImport("user32.dll")]
    static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")]
    static extern bool PostMessageW(IntPtr hwnd, uint msg, IntPtr w, IntPtr l);

    public static bool Owns(Process mail, IntPtr hwnd) {
        int pid;
        return !mail.HasExited && GetWindowThreadProcessId(hwnd, out pid) != 0 && pid == mail.Id;
    }

    public static IntPtr Find(Process mail, string title) {
        mail.Refresh();
        var match = IntPtr.Zero;
        int count = 0;
        foreach (ProcessThread thread in mail.Threads) {
            EnumThreadWindows(thread.Id, delegate(IntPtr hwnd, IntPtr data) {
                if (!Owns(mail, hwnd) || !IsWindowVisible(hwnd)) return true;
                var text = new StringBuilder(128);
                GetWindowText(hwnd, text, text.Capacity);
                if (text.ToString() == title) { match = hwnd; count++; }
                return true;
            }, IntPtr.Zero);
        }
        if (count > 1) throw new Exception("Duplicate window: " + title);
        return match;
    }

    public static void CloseComposer(Process mail, IntPtr hwnd) {
        if (hwnd == IntPtr.Zero || Find(mail, "Compose Message") != hwnd || !Owns(mail, hwnd)
            || !PostMessageW(hwnd, 0x0010, IntPtr.Zero, IntPtr.Zero)) // WM_CLOSE
            throw new Exception("Could not close Mail composer");
    }
}
'@

# Use a separate MTA pipeline so the owner can kill its child even if a provider call blocks.
$probe = {
  param($mail)
  $ErrorActionPreference = 'Stop'
  function Wait-Mail($step, $check) {
    [Console]::WriteLine("Mail UIA: $step")
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
      if ($mail.HasExited) { throw "Mail exited ($($mail.ExitCode)) during $step" }
      try { if (& $check) { return } }
      catch [System.Windows.Automation.ElementNotAvailableException] { }
      Start-Sleep -Milliseconds 150
    } while ($clock.Elapsed.TotalSeconds -lt 15)
    throw "Timed out: $step"
  }

  function Find-Control($hwnd, $name, $role) {
    if (![MailWindows]::Owns($mail, $hwnd)) { throw "Lost Mail window for $name" }
    $root = [AutomationElement]::FromHandle($hwnd)
    if ($root.Current.ProcessId -ne $mail.Id) { throw 'Wrong UIA window owner' }
    $condition = [AndCondition]::new(
      [PropertyCondition]::new([AutomationElement]::NameProperty, $name),
      [PropertyCondition]::new([AutomationElement]::ControlTypeProperty, $role))
    $control = $root.FindFirst([TreeScope]::Descendants, $condition)
    if ($control -and $control.Current.ProcessId -ne $mail.Id) { throw "Wrong owner: $name" }
    return $control
  }

  function Invoke-Inbox($name) {
    $button = Find-Control $inbox $name ([ControlType]::Button)
    $button.GetCurrentPattern([InvokePattern]::Pattern).Invoke()
  }

  function Get-Subject {
    $field = Find-Control $composer 'Subject' ([ControlType]::Edit)
    if ($field) { return $field.GetCurrentPattern([ValuePattern]::Pattern) }
  }

  Wait-Mail 'visible Serena Mail window' {
    [MailWindows]::Find($mail, 'Serena Mail') -ne [IntPtr]::Zero
  }
  $inbox = [MailWindows]::Find($mail, 'Serena Mail')
  Wait-Mail 'inbox sidebar visible' { Find-Control $inbox 'Hide labels' ([ControlType]::Button) }
  foreach ($round in 1, 2) {
    Wait-Mail "Compose message button, round $round" {
      Find-Control $inbox 'Compose message' ([ControlType]::Button)
    }
    if ([MailWindows]::Find($mail, 'Compose Message') -ne [IntPtr]::Zero) {
      throw 'Unexpected existing composer'
    }
    Invoke-Inbox 'Compose message'
    Wait-Mail 'second native window' {
      [MailWindows]::Find($mail, 'Compose Message') -ne [IntPtr]::Zero
    }
    $composer = [MailWindows]::Find($mail, 'Compose Message')
    if ($composer -eq $inbox) { throw 'Composer reused inbox HWND' }
    Wait-Mail 'fresh editable Subject' { Get-Subject }
    $subject = Get-Subject
    if ($subject.Current.Value -ne '') { throw 'Draft leaked between windows' }
    $draft = "Draft $round"
    $subject.SetValue($draft)
    Wait-Mail "composer UIA value: $draft" { (Get-Subject).Current.Value -ceq $draft }

    # The inbox sidebar starts visible; its disclosure vanishes and then returns.
    Invoke-Inbox 'Toggle sidebar'
    Wait-Mail 'inbox sidebar toggled' {
      $marker = Find-Control $inbox 'Hide labels' ([ControlType]::Button)
      ([bool]$marker -eq ($round -eq 2)) -and
        (Find-Control $inbox 'Compose message' ([ControlType]::Button))
    }
    if ((Get-Subject).Current.Value -cne $draft -or
        [MailWindows]::Find($mail, 'Serena Mail') -ne $inbox) { throw 'Window routing failed' }
    [MailWindows]::CloseComposer($mail, $composer)
    Wait-Mail 'composer destroyed' { ![MailWindows]::Owns($mail, $composer) }
  }
  if (![MailWindows]::Owns($mail, $inbox)) { throw 'Lost inbox after closing composer' }
}

$runspace = [RunspaceFactory]::CreateRunspace()
$runspace.ApartmentState = 'MTA'
$runspace.Open()
$worker = [PowerShell]::Create()
$worker.Runspace = $runspace
$start = [Diagnostics.ProcessStartInfo]::new($exe.FullName, '--window')
$start.UseShellExecute = $false
$start.EnvironmentVariables.Remove('SERENA_ACCESSKIT_LIB')
$start.EnvironmentVariables.Remove('SERENA_SDL3_LIB')
$mail = $task = $null
try {
  $mail = [Diagnostics.Process]::Start($start)
  $script = "using namespace System.Windows.Automation`n" + $probe.ToString()
  $task = $worker.AddScript($script).AddArgument($mail).BeginInvoke()
  if (!$task.AsyncWaitHandle.WaitOne(60000)) { throw 'Mail UIA exceeded 60 seconds' }
  $worker.EndInvoke($task)
  if ($worker.HadErrors) { throw $worker.Streams.Error[0] }
} finally {
  if ($mail) {
    if (!$mail.HasExited) { $mail.Kill() }
    if (!$mail.WaitForExit(5000)) { throw 'Mail did not exit' }
    $mail.Dispose()
  }
  if (!$task -or $task.IsCompleted) {
    $worker.Dispose()
    $runspace.Dispose()
  }
}
Write-Host 'Mail UIA passed: compose, edit, route, close and reopen.'
