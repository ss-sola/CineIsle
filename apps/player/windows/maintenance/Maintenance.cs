// Built by scripts/windows_maintenance.py with the Windows .NET Framework compiler.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;

internal static class Maintenance {
    const string Helper = "CineIsleMaintenance.exe", Player = "cineisle.exe";
    const string ListName = "maintenance.txt", Signature = "maintenance.sig";
    const long Limit = 1024L * 1024 * 1024;
    static readonly StringComparer Names = StringComparer.OrdinalIgnoreCase;
    static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
    // Only --check may cancel. Never interrupt a live file replacement.
    static string cancelMarker;
    static readonly Stopwatch cancelPoll = new Stopwatch();
    static void CheckCancellation() {
        if (cancelMarker == null || (cancelPoll.IsRunning && cancelPoll.ElapsedMilliseconds < 50)) return;
        cancelPoll.Restart();
        if (File.Exists(cancelMarker)) throw new OperationCanceledException();
    }
    sealed class CheckedInput : FileStream {
        internal CheckedInput(string path) : base(path, FileMode.Open, FileAccess.Read, FileShare.Read) {}
        public override int Read(byte[] buffer, int offset, int count) {
            CheckCancellation();
            return base.Read(buffer, offset, count);
        }
    }
    static void Require(bool ok) { if (!ok) throw new InvalidDataException(); }
    static string Hex(byte[] bytes) { return BitConverter.ToString(bytes).Replace("-", "").ToLowerInvariant(); }
    static string Hash(byte[] bytes) { using (var sha = SHA256.Create()) return Hex(sha.ComputeHash(bytes)); }
    static string FileHash(string path) {
        using (var input = new CheckedInput(path)) using (var sha = SHA256.Create()) return Hex(sha.ComputeHash(input));
    }
    static void NoLink(string path) {
        try { Require((File.GetAttributes(path) & FileAttributes.ReparsePoint) == 0); }
        catch (FileNotFoundException) {} catch (DirectoryNotFoundException) {}
    }
    static string Inside(string root, string name) {
        var path = root;
        foreach (string piece in name.Split('/')) {
            Require(piece.Length > 0 && !piece.EndsWith(".") && !piece.EndsWith(" ") &&
                piece.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 && !piece.Contains("~") &&
                !Regex.IsMatch(piece, @"^(CON|PRN|AUX|NUL|COM\d|LPT\d)(\.|$)", RegexOptions.IgnoreCase));
            path = Path.Combine(path, piece);
            NoLink(path);
        }
        return path;
    }
    static void Verify(byte[] data, byte[] signature) {
        Require(Build.Modulus.Length == 768 && signature.Length == 384);
        var modulus = new byte[384];
        for (int i = 0; i < modulus.Length; i++) modulus[i] = Convert.ToByte(Build.Modulus.Substring(i * 2, 2), 16);
        using (var rsa = new RSACryptoServiceProvider(new CspParameters(24))) {
            rsa.PersistKeyInCsp = false;
            rsa.ImportParameters(new RSAParameters { Modulus = modulus, Exponent = new byte[]{1,0,1} });
            Require(rsa.VerifyData(data, CryptoConfig.MapNameToOID("SHA256"), signature));
        }
    }
    static bool Newer(string next, string previous) {
        string[] a = next.Split(new[]{'-'}, 2), b = previous.Split(new[]{'-'}, 2);
        int core = new Version(a[0]).CompareTo(new Version(b[0]));
        if (core != 0) return core > 0;
        if (a.Length != b.Length) return a.Length == 1;
        if (a.Length == 1) return false;
        var x = a[1].Split('.'); var y = b[1].Split('.');
        for (int i = 0; i < Math.Min(x.Length, y.Length); i++) {
            if (x[i] == y[i]) continue;
            bool nx = Regex.IsMatch(x[i], "^[0-9]+$"), ny = Regex.IsMatch(y[i], "^[0-9]+$");
            if (nx != ny) return !nx;
            if (nx && x[i].Length != y[i].Length) return x[i].Length > y[i].Length;
            return String.CompareOrdinal(x[i], y[i]) > 0;
        }
        return x.Length > y.Length;
    }

    class Inventory {
        internal readonly string Version;
        internal readonly Dictionary<string,string> Files = new Dictionary<string,string>(Names);
        internal Inventory(byte[] body, byte[] signature, bool installed) {
            Require(body.Length < 2097152 && body.Length > 0 && body.Last() == 10);
            if (!installed || Build.Modulus.Length != 0) Verify(body, signature);
            var text = Utf8.GetString(body);
            var lines = text.TrimEnd('\n').Split('\n');
            var header = lines.First().Split('\t');
            Require(header.Length == 3 && header[0] == "CineIsle-x64" && header[2] == Build.Modulus);
            Version = header[1];
            if (installed) {
                var prefix = text.Substring(0, text.LastIndexOf('\n', text.Length - 2) + 1);
                Require(Hash(Utf8.GetBytes(prefix)) == Build.Inventory && lines.Last().EndsWith("\t" + Helper));
            }
            long total = 0;
            foreach (string line in lines.Skip(1)) {
                var p = line.Split('\t');
                Require(p.Length == 3 && Regex.IsMatch(p[0], "^[a-f0-9]{64}$"));
                long size = Int64.Parse(p[1]);
                Require(size >= 0 && size <= Limit && (total += size) <= Limit);
                string name = p[2];
                Require(name == Helper || name == Player || name == "LICENSE" || name == "NOTICE" ||
                    name == "使用说明.txt" || name.StartsWith("data/", StringComparison.Ordinal) ||
                    name.StartsWith("third_party/", StringComparison.Ordinal) ||
                    (!name.Contains("/") && name.EndsWith(".dll", StringComparison.OrdinalIgnoreCase)));
                Files.Add(name, p[0]);
            }
            Require(Files.ContainsKey(Player) && Files.ContainsKey(Helper) && Files.ContainsKey("data/app.so"));
            Files.Add(ListName, Hash(body));
            if (signature.Length > 0) Files.Add(Signature, Hash(signature));
        }
    }
    static Inventory Installed(string root) {
        var list = Inside(root,ListName);
        Require(new FileInfo(list).Length < 2097152);
        var sig = Inside(root,Signature);
        if (Build.Modulus.Length != 0) Require(new FileInfo(sig).Length == 384);
        var inventory = new Inventory(File.ReadAllBytes(list), Build.Modulus.Length == 0 ? new byte[0] : File.ReadAllBytes(sig), true);
        Require(inventory.Files[Helper] == FileHash(Application.ExecutablePath));
        return inventory;
    }
    static void CopyEntry(ZipArchiveEntry entry, Stream output, long limit) {
        Require(entry.Length <= limit);
        var buf = new byte[65536]; long count = 0;
        using (var input = entry.Open()) {
            int n;
            while ((n = input.Read(buf, 0, buf.Length)) > 0) {
                CheckCancellation();
                Require((count += n) <= entry.Length);
                output.Write(buf, 0, n);
            }
        }
        Require(count == entry.Length);
    }
    static byte[] Read(ZipArchive zip, string name, int limit) {
        using (var output = new MemoryStream()) {
            CopyEntry(zip.GetEntry("CineIsle/" + name), output, limit);
            return output.ToArray();
        }
    }
    static Inventory Prepare(string archive, string expected, Inventory current, string stage,
                             HashSet<string> retained) {
        Require(new FileInfo(archive).Length <= Limit / 2);
        using (var input = File.OpenRead(archive)) using (var zip = new ZipArchive(input, ZipArchiveMode.Read)) {
            var next = new Inventory(Read(zip, ListName, 2097152), Read(zip, Signature, 384), false);
            Require(next.Version == expected && Newer(expected, current.Version));
            bool patch = Path.GetFileName(archive) == "CineIsle-Windows-x64-from-" + current.Version + ".patch";
            bool marker = false;
            var missing = new HashSet<string>(next.Files.Keys, StringComparer.Ordinal);
            long remaining = Limit + 2097152 + 384;
            foreach (var e in zip.Entries) {
                if (e.FullName == "CineIsle/delta.txt") {
                    Require(patch && !marker && Utf8.GetString(Read(zip, "delta.txt", 128)) ==
                        "CineIsle-delta-v1\t" + current.Files[ListName] + "\n");
                    marker = true;
                    continue;
                }
                if (e.FullName == "CineIsle/plugins/" || e.FullName == "CineIsle/download/") {Require(e.Length == 0); continue;}
                Require(e.FullName.StartsWith("CineIsle/", StringComparison.Ordinal));
                var name = e.FullName.Substring(9);
                Require(missing.Remove(name) && ((e.ExternalAttributes >> 16) & 0xf000) != 0xa000 &&
                    (e.ExternalAttributes & 0x400) == 0);
                var path = Inside(stage, name);
                Directory.CreateDirectory(Path.GetDirectoryName(path));
                using (var output = File.Open(path, FileMode.CreateNew)) CopyEntry(e, output, remaining);
                remaining -= e.Length;
                Require(FileHash(path) == next.Files[name]);
            }
            Require(patch == marker);
            // A partial ZIP may omit only files authenticated by BOTH inventories.
            // Run checks the actual installed bytes before any files are moved.
            foreach (string name in missing) {
                string digest;
                Require(patch && current.Files.TryGetValue(name, out digest) && digest == next.Files[name]);
                retained.Add(name);
            }
            return next;
        }
    }
    static void Move(string from, string to, string name) {
        var dest = Inside(to, name);
        Directory.CreateDirectory(Path.GetDirectoryName(dest));
        File.Move(Inside(from,name), dest);
    }
    static void Run(string root, string[] args, bool check) {
        Require(args.Length == 0 || args.Length == 2);
        for (var dir = new DirectoryInfo(root); dir != null; dir = dir.Parent) NoLink(dir.FullName);
        var old = Installed(root);
        var work = Inside(root,".cineisle-" + Guid.NewGuid().ToString("N"));
        var stage = Path.Combine(work,"new"); var backup = Path.Combine(work,"old");
        Directory.CreateDirectory(work);
        bool preserve = false;
        try {
            if (check && args.Length == 2 && args[0].EndsWith(".patch", StringComparison.Ordinal)) {
                cancelMarker = args[0] + ".cancel";
                CheckCancellation();
            }
            var retained = new HashSet<string>(Names);
            var next = args.Length == 0 ? null : Prepare(args[0],args[1],old,stage,retained);
            var managed = new List<string>();
            foreach (var file in old.Files) {
                var path = Inside(root,file.Key);
                if (File.Exists(path) && FileHash(path) == file.Value) {
                    if (!retained.Contains(file.Key)) managed.Add(file.Key);
                }
                else Require(next == null); // Never overwrite a modified installation.
            }
            if (next != null) foreach (var name in next.Files.Keys) {
                var path = Inside(root,name);
                Require(!Directory.Exists(path) && (!File.Exists(path) || old.Files.ContainsKey(name)));
            }
            if (check) return;
            var saved = new Stack<string>(); var added = new Stack<string>();
            try {
                foreach (var name in managed) { Move(root,backup,name); saved.Push(name); }
                if (next != null) {
                    foreach (var name in next.Files.Keys) {
                        if (retained.Contains(name)) continue;
                        Move(stage,root,name);
                        added.Push(name);
                    }
                    Process.Start(new ProcessStartInfo(Inside(root,Player)) { WorkingDirectory = root, UseShellExecute = false });
                }
            } catch {
                preserve = true;
                foreach (var name in added) Move(root,stage,name);
                foreach (var name in saved) Move(backup,root,name);
                preserve = false;
                throw;
            }
            if (next == null) foreach (var name in managed) {
                var dir = Directory.GetParent(Inside(root,name));
                while (dir != null && !Names.Equals(dir.FullName,root)) {
                    try { dir.Delete(false); } catch (IOException) { break; } catch (UnauthorizedAccessException) { break; }
                    dir = dir.Parent;
                }
            }
        } finally {
            // Only this invocation's private transaction folder, never the installation.
            if (!preserve) Directory.Delete(work,true);
        }
    }
    static void Wait(int pid) {
        if (pid == 0) return;
        try { using (var p = Process.GetProcessById(pid)) Require(p.WaitForExit(60000)); }
        catch (ArgumentException) { /* Already exited. */ }
    }
    static string Quote(string arg) { Require(!arg.Contains("\"")); return "\"" + arg + "\""; }
    [STAThread]
    static int Main(string[] args) {
        bool check = args.FirstOrDefault() == "--check";
        try {
            string root = Path.GetDirectoryName(Application.ExecutablePath);
            if (check) { Run(root,args.Skip(1).ToArray(),true); return 0; }
            if (args.FirstOrDefault() == "--worker") {
                root = Path.GetFullPath(args[1]);
                Wait(Int32.Parse(args[2])); Wait(Int32.Parse(args[3]));
                using (var mutex = new System.Threading.Mutex(false,"Local\\CineIsle-" + Hash(Utf8.GetBytes(root.ToUpperInvariant())))) {
                    Require(mutex.WaitOne(0));
                    try {
                        if(args.Length == 4 && MessageBox.Show("仅卸载以下目录的映屿程序文件？\n" + root + "\n插件、下载和个人数据将保留。", "卸载映屿", MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return 0;
                        Run(root,args.Skip(4).ToArray(),false);
                        if(args.Length == 4) MessageBox.Show("卸载完成。用户数据和已修改的文件已保留。", "映屿");
                    } finally { mutex.ReleaseMutex(); }
                }
                return 0;
            }
            Require(args.Length == 0 || (args[0] == "--maintain" && (args.Length == 2 || args.Length == 4)));
            Installed(root);
            var dir = Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), "CineIsle-" + Guid.NewGuid().ToString("N")));
            var copy = Path.Combine(dir.FullName,Helper);
            File.Copy(Application.ExecutablePath,copy);
            var command = new[]{"--worker", root, Process.GetCurrentProcess().Id.ToString(), args.Length == 0 ? "0" : args[1]}.Concat(args.Skip(2));
            Process.Start(new ProcessStartInfo(copy,String.Join(" ",command.Select(Quote))) { UseShellExecute = false, WorkingDirectory = dir.FullName });
            return 0;
        } catch (OperationCanceledException) {
            return 2;
        } catch (Exception) {
            if (!check) MessageBox.Show("维护未完成。请关闭其他映屿窗口并检查目录权限、签名和文件完整性。若有残留 .cineisle- 备份目录，请保留。", "映屿");
            return 1;
        }
    }
}
