#requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Site.ps1"
$site = Get-HJSite -RequireGroup
$vault = Join-Path $site.StateDir 'TeamKeys\HJ-01'

# Keep the list free of plaintext keys. Re-read only the selected item when copying.
function Read-HJTeamEntry([string]$Number, [switch]$IncludeKey) {
    if ($Number -cnotmatch '^0[1-5]$') { throw '编号无效。' }
    $path = Join-Path $vault "$Number.dpapi"
    $secret = ConvertTo-SecureString ([IO.File]::ReadAllText($path).Trim())
    try {
        $data = [Net.NetworkCredential]::new('', $secret).Password | ConvertFrom-Json -AsHashtable
        if ($data.name -cne "团队-$Number" -or [long]$data.id -le 0 -or
            [long]$data.user_id -le 0 -or $data.group_id -ne $site.OpenAIGroupId -or $data.quota -ne 5 -or
            $data.key -cnotmatch '\A[A-Za-z0-9_-]{32,256}\z' -or !$data.expires_at) {
            throw '令牌信息不符合该批次。'
        }
        $entry = [pscustomobject]@{
            Number = $Number
            Name = "团队-$Number"
            Id = [long]$data.id
            Expiry = [datetimeoffset]$data.expires_at
            Marker = Join-Path $vault ('copied-{0}-{1}.flag' -f $Number, [long]$data.id)
            Key = if ($IncludeKey) { $data.key } else { $null }
        }
        return $entry
    } finally {
        $secret.Dispose()
        $data = $null
    }
}

function Format-HJTeamMessage($Entry) {
    $until = $Entry.Expiry.ToOffset([timespan]::FromHours(8)).ToString('yyyy-MM-dd HH:mm:ss')
    return @(
        "Sub2API HJ · $($Entry.Name)"
        '请在支持 OpenAI 兼容接口的客户端中填写以下配置。'
        "Base URL  $($site.Origin)/v1"
        "API Key  $($Entry.Key)"
        '如果客户端会自动添加 /v1，请去掉地址末尾的 /v1。'
        '累计上限为 5 USD（站内计费单位），团队共用账户余额。'
        "到期时间为 $until（北京时间）。"
        "查询个人用量 $($site.Origin)/key-usage"
        '仅限本人使用，请勿转发或发到群里。'
    ) -join [Environment]::NewLine
}

# Set the Windows exclusion formats before publishing any text. Clear only while
# the same form owns the clipboard. Check and clear inside one OpenClipboard lock.
function Initialize-HJClipboard {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;

public static class HJPrivateClipboard {
    [DllImport("user32.dll")] static extern bool OpenClipboard(IntPtr owner);
    [DllImport("user32.dll")] static extern bool CloseClipboard();
    [DllImport("user32.dll")] static extern bool EmptyClipboard();
    [DllImport("user32.dll")] static extern IntPtr GetClipboardOwner();
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern uint RegisterClipboardFormat(string name);
    [DllImport("user32.dll")] static extern IntPtr SetClipboardData(uint format, IntPtr memory);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalAlloc(uint flags, UIntPtr bytes);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalLock(IntPtr memory);
    [DllImport("kernel32.dll")] static extern bool GlobalUnlock(IntPtr memory);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalFree(IntPtr memory);

    static bool Open(IntPtr owner) {
        if (owner == IntPtr.Zero) return false;
        for (int i = 0; i < 8; i++) {
            if (OpenClipboard(owner)) return true;
            Thread.Sleep(25);
        }
        return false;
    }
    static void Put(uint format, int flag, string text = null) {
        if (format == 0) throw new InvalidOperationException();
        int size = text == null ? 4 : checked((text.Length + 1) * 2);
        IntPtr memory = GlobalAlloc(0x42, (UIntPtr)size); // GMEM_MOVEABLE | GMEM_ZEROINIT
        if (memory == IntPtr.Zero) throw new OutOfMemoryException();
        try {
            IntPtr p = GlobalLock(memory);
            if (p == IntPtr.Zero) throw new InvalidOperationException();
            try {
                if (text == null) Marshal.WriteInt32(p, flag);
                else for (int i = 0; i < text.Length; i++) Marshal.WriteInt16(p, 2 * i, (short)text[i]);
            } finally { GlobalUnlock(memory); }
            if (SetClipboardData(format, memory) == IntPtr.Zero) throw new InvalidOperationException();
            memory = IntPtr.Zero; // Windows now owns this allocation
        } finally { if (memory != IntPtr.Zero) GlobalFree(memory); }
    }
    public static void Copy(IntPtr owner, string text) {
        if (!Open(owner)) throw new InvalidOperationException();
        try {
            if (!EmptyClipboard()) throw new InvalidOperationException();
            Put(RegisterClipboardFormat("ExcludeClipboardContentFromMonitorProcessing"), 1);
            Put(RegisterClipboardFormat("CanIncludeInClipboardHistory"), 0);
            Put(RegisterClipboardFormat("CanUploadToCloudClipboard"), 0);
            Put(13, 0, text); // CF_UNICODETEXT
        } finally { CloseClipboard(); }
    }
    public static bool ClearOwned(IntPtr owner) {
        if (!Open(owner)) return false;
        try { return GetClipboardOwner() != owner || EmptyClipboard(); }
        finally { CloseClipboard(); }
    }
}
'@
}

function Show-HJTeamWindow {
    Add-Type -AssemblyName System.Windows.Forms
    [Windows.Forms.Application]::EnableVisualStyles()
    $form = [Windows.Forms.Form]::new()
    $form.Text = 'Sub2API HJ · 逐人分发令牌'
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.Font = [Drawing.Font]::new('Microsoft YaHei UI', 10)
    $form.AutoScaleMode = 'Dpi'
    $form.AutoScaleDimensions = [Drawing.SizeF]::new(96,96)
    $form.ClientSize = [Drawing.Size]::new(650, 410)
    $form.BackColor = [Drawing.Color]::White
    $info = [Windows.Forms.Label]::new()
    $info.SetBounds(22,17,610,60)
    $info.Text = "HJ-01   /   OpenAI-托管   /   每人累计 5 USD 站内额度" + [Environment]::NewLine +
        '一次只选一人。请核对私聊对象，切勿发到群里。已复制不代表已发送。'
    $list = [Windows.Forms.ListView]::new()
    $list.SetBounds(22,78,606,190)
    $list.View = 'Details'
    $list.HeaderStyle = 'Nonclickable'
    $list.FullRowSelect = $true
    $list.MultiSelect = $false
    $list.HideSelection = $false
    $list.GridLines = $true
    $null = $list.Columns.Add('编号',70)
    $null = $list.Columns.Add('名称',115)
    $null = $list.Columns.Add('到期时间（北京时间）',250)
    $null = $list.Columns.Add('复制记录',140)
    foreach ($i in 1..5) {
        $num = '{0:D2}' -f $i
        $item = [Windows.Forms.ListViewItem]::new($num)
        $null = $item.SubItems.Add("团队-$num")
        try {
            $entry = Read-HJTeamEntry $num
            $expiry = $entry.Expiry.ToOffset([timespan]::FromHours(8)).ToString('yyyy-MM-dd HH:mm:ss')
            $flag = if ([IO.File]::Exists($entry.Marker)) { '已复制' } else { '未复制' }
            if ($entry.Expiry -gt [datetimeoffset]::Now) { $item.Tag = $entry }
            else { $expiry += '  已过期' }
        } catch {
            $expiry = '文件缺失或无法解密'
            $flag = '—'
        }
        if (!$item.Tag) { $item.ForeColor = [Drawing.Color]::DimGray }
        $null = $item.SubItems.Add($expiry)
        $null = $item.SubItems.Add($flag)
        $null = $list.Items.Add($item)
    }
    $share = [Windows.Forms.Button]::new()
    $share.SetBounds(22,281,216,44)
    $share.Text = '复制私信（含密钥）'
    $share.BackColor = [Drawing.Color]::FromArgb(0,106,93)
    $share.ForeColor = [Drawing.Color]::White
    $share.FlatStyle = 'Flat'
    $keyOnly = [Windows.Forms.Button]::new()
    $keyOnly.SetBounds(249,281,162,44)
    $keyOnly.Text = '仅复制密钥'
    $clear = [Windows.Forms.Button]::new()
    $clear.SetBounds(422,281,206,44)
    $clear.Text = '立即清除本次复制'
    $status = [Windows.Forms.Label]::new()
    $status.SetBounds(22,342,606,60)
    $status.Text = '请先选择编号。复制后请在 60 秒内粘贴，关闭窗口也会清除本次复制。'
    $share.Enabled = $keyOnly.Enabled = $clear.Enabled = $false
    $form.Controls.AddRange(@($info, $list, $share, $keyOnly, $clear, $status))
    $timer = [Windows.Forms.Timer]::new()
    $timer.Interval = 500
    $pending = @{ Clock = [Diagnostics.Stopwatch]::new(); Note = ''; Purging = $false }
    $clearText = {
        if (!$pending.Clock.IsRunning) { return }
        $pending.Purging = $true
        if ([HJPrivateClipboard]::ClearOwned($form.Handle)) {
            $timer.Stop()
            $pending.Clock.Reset()
            $pending.Purging = $false
            $clear.Enabled = $false
            $status.Text = '本工具复制的内容已清除或已被替换。'
        } else {
            $status.Text = '剪贴板正忙，正在重试清除。请勿粘贴。'
        }
    }
    $list.Add_SelectedIndexChanged({
        # Avoid carrying the previous person's key into the next private chat.
        & $clearText
        $share.Enabled = $keyOnly.Enabled = ($list.SelectedItems.Count -eq 1 -and
            $null -ne $list.SelectedItems[0].Tag)
    })
    $onCopy = {
        param($source, $unused)
        if ($list.SelectedItems.Count -ne 1) { return }
        $row = $list.SelectedItems[0]
        $meta = $row.Tag
        if (!$meta) { return }
        try {
            & $clearText
            if ($pending.Purging) { return }
            $record = Read-HJTeamEntry $meta.Number -IncludeKey
            if ($record.Id -ne $meta.Id -or $record.Expiry -ne $meta.Expiry -or
                $record.Expiry -le [datetimeoffset]::Now) {
                $status.Text = '令牌已更换或过期，未复制。请重新打开本工具。'
                return
            }
            $only = ($source -eq $keyOnly)
            $payload = if ($only) { $record.Key } else { Format-HJTeamMessage $record }
            [HJPrivateClipboard]::Copy($form.Handle, $payload)
            $pending.Clock.Restart()
            $clear.Enabled = $true
            $timer.Start()
            $what = if ($only) { '密钥' } else { '私信' }
            $pending.Note = "已复制 $($record.Name) 的$what。"
            try {
                if (![IO.File]::Exists($meta.Marker)) {
                    [IO.File]::Open($meta.Marker, [IO.FileMode]::CreateNew).Dispose()
                }
                $row.SubItems[3].Text = '已复制'
            } catch {
                $row.SubItems[3].Text = '已复制（本次）'
            }
            $status.Text = $pending.Note + '请在 60 秒内粘贴。'
        } catch {
            $status.Text = '复制失败，请勿粘贴。请检查文件或稍后重试。'
        } finally {
            $record = $null
            $payload = $null
        }
    }
    $share.Add_Click($onCopy)
    $keyOnly.Add_Click($onCopy)
    $clear.Add_Click({ & $clearText })
    $timer.Add_Tick({
        $left = 60 - [int][Math]::Floor($pending.Clock.Elapsed.TotalSeconds)
        if ($left -le 0 -or $pending.Purging) { & $clearText }
        else { $status.Text = $pending.Note + "本次复制将在 $left 秒后清除。请勿使用第三方剪贴板管理器。" }
    })
    $form.Add_FormClosing({
        param($source, $eventArgs)
        & $clearText
        if ($pending.Clock.IsRunning -and $eventArgs.CloseReason -eq 'UserClosing') {
            $eventArgs.Cancel = $true
            $status.Text = '剪贴板正忙，请稍后再关闭。'
        }
    })
    try { $null = $form.ShowDialog() }
    finally { $timer.Dispose(); $form.Dispose() }
}

try {
    if (!$IsWindows -or [Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
        throw '请使用配套启动程序。'
    }
    Initialize-HJClipboard
    Show-HJTeamWindow
} catch {
    Write-Host '无法打开分发窗口。请用当前 Windows 账户双击 06 号启动文件。'
    exit 1
}
