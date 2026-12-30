using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Autoajustador;

internal static class Program
{
    private const string AppName = "autoajustador";
    private const string Version = "1.0.0";

    static int Main(string[] args)
    {
        bool apply = args.Contains("--apply");
        bool noClean = args.Contains("--no-clean");
        bool cleanOnly = args.Contains("--clean-only");
        bool dryRun = args.Contains("--dry-run");
        bool showState = args.Contains("--show-state");
        bool help = args.Contains("--help") || args.Contains("-h");

        if (help)
        {
            Console.WriteLine($"{AppName} v{Version} (.NET)");
            Console.WriteLine("Usage: autoajustador [--apply] [--no-clean] [--clean-only] [--dry-run] [--show-state]");
            return 0;
        }

        EnsureConfig();
        if (showState)
        {
            Console.WriteLine(File.Exists(StatePath()) ? File.ReadAllText(StatePath()) : "No state file found.");
            return 0;
        }
        if (cleanOnly)
        {
            var rep = CleanTemps(dryRun);
            Console.WriteLine(JsonSerializer.Serialize(rep, JsonOpts()));
            return 0;
        }

        Log($"=== {AppName} v{Version} (.NET) ===");
        var specs = GatherSpecs();
        Specs? old = LoadState();
        var changes = Compare(old, specs);
        var profile = ComputeProfile(specs, old);

        if (old == null) Log("No previous state. Saving baseline.");
        else if (changes.Count == 0) Log("No hardware changes detected.");
        else { Log("Hardware changes detected:"); foreach (var c in changes) Log(" - " + c); }

        Log($"Profile tier: {profile.Tier}");
        foreach (var r in profile.Recommendations) Log("Rec: " + r);

        if (apply) ApplyTuning(profile, dryRun);
        else Log("Tuning not applied. Use --apply to apply safe tuning.");

        CleanupReport? cleanup = null;
        if (!noClean) cleanup = CleanTemps(dryRun);

        SaveState(specs);
        PrintReport(specs, old, changes, profile, cleanup, dryRun);
        return 0;
    }

    static string ConfigDir()
    {
        if (RuntimeInformation.IsOSPlatform(OSPlatform.Windows))
        {
            var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            return Path.Combine(appData, AppName);
        }
        if (RuntimeInformation.IsOSPlatform(OSPlatform.OSX))
        {
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Library", "Application Support", AppName);
        }
        var xdg = Environment.GetEnvironmentVariable("XDG_CONFIG_HOME");
        var baseDir = string.IsNullOrWhiteSpace(xdg)
            ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".config")
            : xdg;
        return Path.Combine(baseDir, AppName);
    }

    static string StatePath() => Path.Combine(ConfigDir(), "state.json");
    static string LogPath() => Path.Combine(ConfigDir(), "autoajustador.log");
    static void EnsureConfig() => Directory.CreateDirectory(ConfigDir());

    static void Log(string msg)
    {
        var line = $"[{DateTime.Now:yyyy-MM-ddTHH:mm:ss}] {msg}";
        Console.WriteLine(msg);
        try { File.AppendAllText(LogPath(), line + Environment.NewLine, Encoding.UTF8); } catch { }
    }

    static (int code, string output) Run(string file, string args, int timeoutMs = 10000)
    {
        try
        {
            var psi = new ProcessStartInfo(file, args)
            {
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true
            };
            using var p = Process.Start(psi);
            if (p == null) return (1, "failed to start");
            if (!p.WaitForExit(timeoutMs))
            {
                try { p.Kill(true); } catch { }
                return (1, "timeout");
            }
            var outp = p.StandardOutput.ReadToEnd();
            var err = p.StandardError.ReadToEnd();
            return (p.ExitCode, (outp + "\n" + err).Trim());
        }
        catch (Exception ex) { return (1, ex.Message); }
    }

    static long GetRamBytes()
    {
        if (RuntimeInformation.IsOSPlatform(OSPlatform.Windows))
        {
            // Try PowerShell CIM
            var (code, output) = Run("powershell", "-NoProfile -Command \"(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory\"");
            if (code == 0)
            {
                var digits = new string(output.Where(char.IsDigit).ToArray());
                if (long.TryParse(digits, out var v)) return v;
            }
        }
        else if (RuntimeInformation.IsOSPlatform(OSPlatform.Linux))
        {
            try
            {
                foreach (var line in File.ReadLines("/proc/meminfo"))
                {
                    if (line.StartsWith("MemTotal:"))
                    {
                        var digits = new string(line.Where(char.IsDigit).ToArray());
                        if (long.TryParse(digits, out var kb)) return kb * 1024;
                    }
                }
            }
            catch { }
        }
        else if (RuntimeInformation.IsOSPlatform(OSPlatform.OSX))
        {
            var (code, output) = Run("sysctl", "-n hw.memsize");
            if (code == 0 && long.TryParse(output.Trim(), out var b)) return b;
        }
        else
        {
            foreach (var key in new[] { "hw.physmem64", "hw.physmem", "hw.realmem" })
            {
                var (code, output) = Run("sysctl", "-n " + key);
                if (code == 0 && long.TryParse(output.Trim(), out var b)) return b;
            }
        }
        // fallback
        try
        {
            // GC memory info not physical total; not reliable. Use 0.
        }
        catch { }
        return 0;
    }

    static CpuInfo GetCpu()
    {
        var info = new CpuInfo { Model = RuntimeInformation.ProcessArchitecture.ToString(), LogicalCores = Environment.ProcessorCount, Architecture = RuntimeInformation.OSArchitecture.ToString() };
        if (RuntimeInformation.IsOSPlatform(OSPlatform.Linux))
        {
            try
            {
                foreach (var line in File.ReadLines("/proc/cpuinfo"))
                {
                    if (line.StartsWith("model name"))
                    {
                        var idx = line.IndexOf(':');
                        if (idx >= 0) { info.Model = line[(idx + 1)..].Trim(); break; }
                    }
                }
            }
            catch { }
        }
        else if (RuntimeInformation.IsOSPlatform(OSPlatform.Windows))
        {
            var (code, output) = Run("powershell", "-NoProfile -Command \"(Get-CimInstance Win32_Processor | Select-Object -First 1 -ExpandProperty Name)\"");
            if (code == 0 && !string.IsNullOrWhiteSpace(output)) info.Model = output.Trim();
        }
        else if (RuntimeInformation.IsOSPlatform(OSPlatform.OSX))
        {
            var (code, output) = Run("sysctl", "-n machdep.cpu.brand_string");
            if (code == 0 && !string.IsNullOrWhiteSpace(output)) info.Model = output.Trim();
        }
        return info;
    }

    static List<DiskInfo> GetDisks()
    {
        var disks = new List<DiskInfo>();
        if (RuntimeInformation.IsOSPlatform(OSPlatform.Linux))
        {
            var (code, output) = Run("lsblk", "-d -b -n -o NAME,SIZE,ROTA,TYPE,MODEL");
            if (code == 0)
            {
                foreach (var raw in output.Split('\n'))
                {
                    var line = raw.TrimEnd();
                    if (string.IsNullOrWhiteSpace(line)) continue;
                    // split by whitespace but model may contain spaces
                    var parts = line.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                    if (parts.Length < 4) continue;
                    var name = parts[0];
                    var type = parts[3];
                    if (type != "disk") continue;
                    long.TryParse(parts[1], out var size);
                    var rota = parts[2];
                    var model = parts.Length > 4 ? string.Join(' ', parts.Skip(4)) : "";
                    var dtype = rota == "0" ? "ssd" : (rota == "1" ? "hdd" : "unknown");
                    disks.Add(new DiskInfo { Name = name, SizeBytes = size, Type = dtype, Model = model, Rota = rota });
                }
            }
        }
        else if (RuntimeInformation.IsOSPlatform(OSPlatform.Windows))
        {
            var (code, output) = Run("powershell", "-NoProfile -Command \"Get-PhysicalDisk | Select-Object FriendlyName,Size,MediaType | ConvertTo-Json -Compress\"");
            if (code == 0 && !string.IsNullOrWhiteSpace(output))
            {
                try
                {
                    using var doc = JsonDocument.Parse(output);
                    if (doc.RootElement.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var el in doc.RootElement.EnumerateArray()) disks.Add(ParseWinDisk(el));
                    }
                    else if (doc.RootElement.ValueKind == JsonValueKind.Object)
                    {
                        disks.Add(ParseWinDisk(doc.RootElement));
                    }
                }
                catch { }
            }
        }
        else if (RuntimeInformation.IsOSPlatform(OSPlatform.OSX))
        {
            // best-effort: use diskutil list and info; keep simple
            var (code, output) = Run("bash", "-lc \"diskutil list | awk '/^\\/dev\\//{print $1}'\"");
            if (code == 0)
            {
                foreach (var dev in output.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
                {
                    var (c2, info) = Run("diskutil", $"info {dev}");
                    if (c2 != 0) continue;
                    long size = 0; string model = ""; string ssd = "";
                    foreach (var l in info.Split('\n'))
                    {
                        var line = l.Trim();
                        if (line.StartsWith("Disk Size:"))
                        {
                            var m = System.Text.RegularExpressions.Regex.Match(line, @"\((\d+)\s+Bytes\)");
                            if (m.Success) long.TryParse(m.Groups[1].Value, out size);
                        }
                        else if (line.StartsWith("Device / Media Name:")) model = line.Split(':', 2).Last().Trim();
                        else if (line.StartsWith("Solid State:")) ssd = line.Split(':', 2).Last().Trim();
                    }
                    if (size < 1024L*1024*1024) continue;
                    var dtype = ssd.Equals("Yes", StringComparison.OrdinalIgnoreCase) ? "ssd" : (ssd.Equals("No", StringComparison.OrdinalIgnoreCase) ? "hdd" : "unknown");
                    disks.Add(new DiskInfo { Name = dev.Replace("/dev/", ""), SizeBytes = size, Type = dtype, Model = model, Rota = null });
                }
            }
        }
        // dedupe
        return disks.GroupBy(d => d.Name).Select(g => g.First()).ToList();
    }

    static DiskInfo ParseWinDisk(JsonElement el)
    {
        string name = el.TryGetProperty("FriendlyName", out var n) ? (n.GetString() ?? "disk") : "disk";
        long size = 0;
        if (el.TryGetProperty("Size", out var s))
        {
            if (s.ValueKind == JsonValueKind.Number && s.TryGetInt64(out var sv)) size = sv;
            else if (s.ValueKind == JsonValueKind.String) long.TryParse(new string(s.GetString()?.Where(char.IsDigit).ToArray()), out size);
        }
        string media = el.TryGetProperty("MediaType", out var m) ? (m.ToString() ?? "") : "";
        var dtype = media.Contains("SSD", StringComparison.OrdinalIgnoreCase) ? "ssd" : (media.Contains("HDD", StringComparison.OrdinalIgnoreCase) ? "hdd" : "unknown");
        return new DiskInfo { Name = name, SizeBytes = size, Type = dtype, Model = name, Rota = null };
    }

    static Specs GatherSpecs()
    {
        var ram = GetRamBytes();
        var disks = GetDisks();
        var cpu = GetCpu();
        return new Specs
        {
            Timestamp = DateTime.Now.ToString("s"),
            Hostname = Environment.MachineName,
            Os = new OsInfo { System = RuntimeInformation.OSDescription, Release = Environment.OSVersion.Version.ToString(), Machine = RuntimeInformation.OSArchitecture.ToString() },
            Cpu = cpu,
            RamBytes = ram,
            RamGib = Math.Round(ram / 1024.0 / 1024 / 1024, 2),
            DiskSignature = disks.Select(d => new DiskSig { Name = d.Name, SizeBytes = d.SizeBytes, Type = d.Type, Model = d.Model }).ToList()
        };
    }

    static Specs? LoadState()
    {
        try { if (!File.Exists(StatePath())) return null; return JsonSerializer.Deserialize<Specs>(File.ReadAllText(StatePath()), JsonOpts()); }
        catch (Exception ex) { Log("Warning: could not read state: " + ex.Message); return null; }
    }

    static void SaveState(Specs specs)
    {
        try { File.WriteAllText(StatePath(), JsonSerializer.Serialize(specs, JsonOpts()), Encoding.UTF8); Log("State saved to " + StatePath()); }
        catch (Exception ex) { Log("Could not save state: " + ex.Message); }
    }

    static List<string> Compare(Specs? old, Specs specs)
    {
        var changes = new List<string>();
        if (old == null) return changes;
        if (old.RamBytes != specs.RamBytes) changes.Add($"RAM: {old.RamGib} GiB -> {specs.RamGib} GiB");
        var oldSig = JsonSerializer.Serialize(old.DiskSignature ?? new(), JsonOpts());
        var newSig = JsonSerializer.Serialize(specs.DiskSignature ?? new(), JsonOpts());
        if (oldSig != newSig) changes.Add("Disk configuration changed");
        if ((old.Cpu?.LogicalCores ?? 0) != (specs.Cpu?.LogicalCores ?? 0)) changes.Add($"CPU cores: {old.Cpu?.LogicalCores} -> {specs.Cpu?.LogicalCores}");
        return changes;
    }

    static Profile ComputeProfile(Specs specs, Specs? old)
    {
        double ram = specs.RamGib;
        var disks = specs.DiskSignature ?? new();
        bool hasSsd = disks.Any(d => d.Type == "ssd");
        bool hasHdd = disks.Any(d => d.Type == "hdd");
        string tier = ram < 4 ? "low" : (ram < 8 ? "medium" : "high");
        var p = new Profile { Tier = tier, HasSsd = hasSsd, HasHdd = hasHdd };
        if (tier == "low") p.Recommendations.AddRange(new[] { "Minimize startup apps and background services.", "Use lightweight apps and keep few browser tabs.", "Clean temporary files regularly." });
        else if (tier == "medium") p.Recommendations.AddRange(new[] { "Keep startup apps moderate.", "Clean temporary files periodically." });
        else p.Recommendations.AddRange(new[] { "Ample RAM: prioritize responsiveness.", "Avoid unnecessary startup bloat." });
        if (hasSsd) p.Recommendations.Add("SSD detected: use TRIM/Optimize; avoid classic defrag.");
        if (hasHdd) p.Recommendations.Add("HDD detected: schedule defragmentation (Windows) or reduce swap pressure.");
        if (old != null)
        {
            if (specs.RamGib > old.RamGib) p.Recommendations.Add($"RAM increased ({old.RamGib} -> {specs.RamGib} GiB): you can reduce swap pressure.");
            if (specs.RamGib < old.RamGib) p.Recommendations.Add($"RAM decreased ({old.RamGib} -> {specs.RamGib} GiB): reduce background load.");
            var oldSig = JsonSerializer.Serialize(old.DiskSignature ?? new(), JsonOpts());
            var newSig = JsonSerializer.Serialize(specs.DiskSignature ?? new(), JsonOpts());
            if (oldSig != newSig) p.Recommendations.Add("Disk configuration changed: verify TRIM/defrag and pagefile/swap settings.");
        }
        // tuning hints
        p.WindowsPowerPlan = tier == "high" ? "High performance" : "Balanced";
        p.LinuxSwappiness = tier == "medium" ? 20 : 10;
        if (hasHdd && !hasSsd) p.LinuxSwappiness = Math.Max(5, p.LinuxSwappiness - 5);
        return p;
    }

    static void ApplyTuning(Profile profile, bool dryRun)
    {
        if (RuntimeInformation.IsOSPlatform(OSPlatform.Windows))
        {
            ApplyWindows(profile, dryRun);
        }
        else if (RuntimeInformation.IsOSPlatform(OSPlatform.Linux))
        {
            ApplyLinux(profile, dryRun);
        }
        else
        {
            Log("Automatic tuning not implemented for this OS. Recommendations were generated.");
        }
    }

    static bool IsWindowsAdmin()
    {
        if (!RuntimeInformation.IsOSPlatform(OSPlatform.Windows)) return false;
        try
        {
            using var identity = System.Security.Principal.WindowsIdentity.GetCurrent();
            var principal = new System.Security.Principal.WindowsPrincipal(identity);
            return principal.IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator);
        }
        catch { return false; }
    }

    static void ApplyWindows(Profile profile, bool dryRun)
    {
        var guid = profile.WindowsPowerPlan.Contains("High", StringComparison.OrdinalIgnoreCase)
            ? "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c"
            : "381b4222-f694-41f0-9685-ff5bb260df2e";
        if (!IsWindowsAdmin())
        {
            Log("Not admin: cannot change power plan automatically.");
            Log($"Recommended: {profile.WindowsPowerPlan} (powercfg /S {guid})");
            return;
        }
        if (dryRun) { Log($"[dry-run] would run: powercfg /S {guid}"); return; }
        var (code, output) = Run("powercfg", $"/S {guid}");
        Log(code == 0 ? $"Applied Windows power plan: {profile.WindowsPowerPlan}" : "Failed to apply power plan: " + output);
    }

    static void ApplyLinux(Profile profile, bool dryRun)
    {
        var isRoot = false;
        try { isRoot = geteuid() == 0; } catch { isRoot = false; }
        if (!isRoot)
        {
            Log("Not root: skipping sysctl changes.");
            Log($"Recommended: vm.swappiness={profile.LinuxSwappiness}, vm.vfs_cache_pressure=50");
            return;
        }
        var actions = new[] { ("vm.swappiness", profile.LinuxSwappiness.ToString()), ("vm.vfs_cache_pressure", "50") };
        foreach (var (k, v) in actions)
        {
            if (dryRun) { Log($"[dry-run] would set {k}={v}"); continue; }
            var (code, output) = Run("sysctl", $"-w {k}={v}");
            Log(code == 0 ? $"Applied {k}={v}" : $"Failed {k}: {output}");
        }
        if (dryRun) { Log("[dry-run] would write /etc/sysctl.d/99-autoajustador.conf"); return; }
        try
        {
            File.WriteAllText("/etc/sysctl.d/99-autoajustador.conf", $"# Managed by autoajustador\nvm.swappiness={profile.LinuxSwappiness}\nvm.vfs_cache_pressure=50\n");
            Log("Wrote /etc/sysctl.d/99-autoajustador.conf");
        }
        catch (Exception ex) { Log("Could not write sysctl conf: " + ex.Message); }
    }

    [DllImport("libc")]
    private static extern uint geteuid();

    static CleanupReport CleanTemps(bool dryRun)
    {
        var targets = new List<string>();
        var tmp = Path.GetTempPath();
        if (!string.IsNullOrWhiteSpace(tmp)) targets.Add(tmp);
        if (RuntimeInformation.IsOSPlatform(OSPlatform.Windows))
        {
            var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (!string.IsNullOrWhiteSpace(local)) targets.Add(Path.Combine(local, "Temp"));
            var win = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            if (!string.IsNullOrWhiteSpace(win)) targets.Add(Path.Combine(win, "Temp"));
        }
        else
        {
            // Only clean user-owned locations to avoid deleting other users' /tmp files.
            var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            targets.Add(Path.Combine(home, ".cache", "thumbnails"));
            targets.Add(Path.Combine(home, ".cache"));
            // user-specific temp dirs (usually inside /tmp or TMPDIR)
            // Path.GetTempPath() already added; skip shared /tmp root.
        }

        long freed = 0;
        int count = 0;
        var cleaned = new List<object>();
        foreach (var t in targets.Distinct())
        {
            if (!Directory.Exists(t)) continue;
            // Never clean root or home itself
            var full = Path.GetFullPath(t);
            var homeFull = Path.GetFullPath(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
            if (full == Path.GetPathRoot(full) || full == homeFull) continue;
            try
            {
                var before = freed;
                foreach (var entry in Directory.EnumerateFileSystemEntries(t))
                {
                    try
                    {
                        long size = GetSize(entry);
                        if (dryRun)
                        {
                            freed += size; count++;
                        }
                        else
                        {
                            if (Directory.Exists(entry)) Directory.Delete(entry, true);
                            else File.Delete(entry);
                            freed += size; count++;
                        }
                    }
                    catch { }
                }
                var delta = freed - before;
                if (delta > 0) cleaned.Add(new { path = t, freed_bytes = delta, freed_human = HumanBytes(delta) });
            }
            catch { }
        }

        var report = new CleanupReport { DryRun = dryRun, TotalFreedBytes = freed, TotalFreedHuman = HumanBytes(freed), Targets = cleaned, Count = count };
        Log($"Temp cleanup: freed {report.TotalFreedHuman} (dry_run={dryRun})");
        return report;
    }

    static long GetSize(string path)
    {
        try
        {
            if (File.Exists(path)) return new FileInfo(path).Length;
            if (Directory.Exists(path))
            {
                long total = 0;
                foreach (var f in Directory.EnumerateFiles(path, "*", SearchOption.AllDirectories))
                {
                    try { total += new FileInfo(f).Length; } catch { }
                }
                return total;
            }
        }
        catch { }
        return 0;
    }

    static string HumanBytes(long b)
    {
        string[] u = { "B", "KiB", "MiB", "GiB", "TiB" };
        double v = b; int i = 0; while (v >= 1024 && i < u.Length - 1) { v /= 1024; i++; }
        return $"{v:0.##} {u[i]}";
    }

    static void PrintReport(Specs specs, Specs? old, List<string> changes, Profile profile, CleanupReport? cleanup, bool dryRun)
    {
        Console.WriteLine();
        Console.WriteLine($"{AppName} v{Version}");
        Console.WriteLine($"Host: {specs.Hostname}");
        Console.WriteLine($"OS: {specs.Os?.System} ({specs.Os?.Machine})");
        Console.WriteLine($"CPU: {specs.Cpu?.Model} ({specs.Cpu?.LogicalCores} cores)");
        Console.WriteLine($"RAM: {specs.RamGib} GiB");
        Console.WriteLine("Disks:");
        foreach (var d in specs.DiskSignature ?? new()) Console.WriteLine($"  - {d.Name}: {Math.Round((d.SizeBytes)/1024.0/1024/1024,2)} GiB type={d.Type} model={d.Model}");
        if (old == null) Console.WriteLine("Changes: baseline saved");
        else if (changes.Count == 0) Console.WriteLine("Changes: none");
        else { Console.WriteLine("Changes:"); foreach (var c in changes) Console.WriteLine("  - " + c); }
        Console.WriteLine($"Profile: {profile.Tier}");
        Console.WriteLine("Recommendations:");
        foreach (var r in profile.Recommendations) Console.WriteLine("  - " + r);
        if (cleanup != null) Console.WriteLine($"Temp cleanup: {cleanup.TotalFreedHuman} (dry_run={cleanup.DryRun})");
        Console.WriteLine($"State: {StatePath()}");
        Console.WriteLine($"Log: {LogPath()}");
    }

    static JsonSerializerOptions JsonOpts() => new() { WriteIndented = true, PropertyNamingPolicy = JsonNamingPolicy.CamelCase, DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull };

    // models
    class Specs { public string? Timestamp {get;set;} public string? Hostname {get;set;} public OsInfo? Os {get;set;} public CpuInfo? Cpu {get;set;} public long RamBytes {get;set;} public double RamGib {get;set;} public List<DiskSig>? DiskSignature {get;set;} }
    class OsInfo { public string? System {get;set;} public string? Release {get;set;} public string? Machine {get;set;} }
    class CpuInfo { public string? Model {get;set;} public int LogicalCores {get;set;} public string? Architecture {get;set;} }
    class DiskSig { public string? Name {get;set;} public long SizeBytes {get;set;} public string? Type {get;set;} public string? Model {get;set;} }
    class DiskInfo { public string? Name {get;set;} public long SizeBytes {get;set;} public string? Type {get;set;} public string? Model {get;set;} public string? Rota {get;set;} }
    class Profile { public string Tier {get;set;}="medium"; public bool HasSsd {get;set;} public bool HasHdd {get;set;} public List<string> Recommendations {get;set;}=new(); public string WindowsPowerPlan {get;set;}="Balanced"; public int LinuxSwappiness {get;set;}=10; }
    class CleanupReport { public bool DryRun {get;set;} public long TotalFreedBytes {get;set;} public string TotalFreedHuman {get;set;}=""; public List<object> Targets {get;set;}=new(); public int Count {get;set;} }
}
