using System.Diagnostics;
using System.IO.Compression;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;
using System.Text.RegularExpressions;

internal static class Program
{
    private const string AppExe = "jawafa_erp_ai.exe";
    private const long MaxArchiveBytes = 512L * 1024 * 1024;
    private static readonly string Root = AppContext.BaseDirectory;
    private static readonly string Versions = Path.Combine(Root, "versions");
    private static readonly string StatePath = Path.Combine(Root, "update-state.json");
    private static readonly JsonSerializerOptions JsonOptions = new() { PropertyNameCaseInsensitive = true };
    private static readonly HttpClient Http = new(new HttpClientHandler
    {
        AllowAutoRedirect = false,
        AutomaticDecompression = DecompressionMethods.None,
    }) { Timeout = TimeSpan.FromSeconds(12) };

    private record Config(string ManifestUrl, string PublisherCertificate, string InstalledVersion);
    private record Envelope(string Payload, string Signature);
    private record Release(string Version, string Archive, string Sha256, long Size);
    private record UpdateState(string Current, string? Previous, string? Staged, string? Rejected = null);

    [STAThread]
    private static int Main(string[] args)
    {
        if (args.Length != 0 && (args.Length != 1 || args[0] != "--check-update")) return 1;
        var checkOnly = args.Length == 1;
        // Mutex is released on the same thread that acquired it.
        using var instance = new Mutex(true, "Local\\Jawafa.Erp.Launcher", out var ownsInstance);
        if (!ownsInstance) return checkOnly ? 2 : 0;
        try
        {
            return Run(checkOnly).GetAwaiter().GetResult();
        }
        catch
        {
            return 1;
        }
        finally
        {
            instance.ReleaseMutex();
        }
    }

    private static async Task<int> Run(bool checkOnly)
    {
        using var configStream = Assembly.GetExecutingAssembly()
            .GetManifestResourceStream("jawafa-update.json") ?? throw new InvalidDataException();
        var config = JsonSerializer.Deserialize<Config>(configStream, JsonOptions) ?? throw new InvalidDataException();
        var manifest = new Uri(config.ManifestUrl);
        if (manifest.Scheme != Uri.UriSchemeHttps || manifest.UserInfo.Length != 0 || manifest.Fragment.Length != 0 || manifest.Query.Length != 0)
            return 1;
        using var publisher = new X509Certificate2(Convert.FromBase64String(config.PublisherCertificate));
        if (checkOnly)
        {
            // Never switch binaries, close a register or start another client here.
            return await PrepareUpdate(config, publisher, manifest, ReadState(config.InstalledVersion));
        }
        if (RunningApp()) return 0;

        var state = ReadState(config.InstalledVersion);
        if (state.Staged is { } staged && IsNewer(staged, state.Current) && SignedApp(staged, publisher))
        {
            state = new UpdateState(staged, state.Current, null, state.Rejected);
            WriteState(state);
        }
        var active = state.Current;
        if (!SignedApp(active, publisher)) active = state.Previous ?? config.InstalledVersion;
        if (!SignedApp(active, publisher)) return 1;
        Process? started;
        try
        {
            started = Start(active);
        }
        catch (System.ComponentModel.Win32Exception) when (active == state.Current && state.Previous is not null && SignedApp(state.Previous, publisher))
        {
            var rejected = active;
            active = state.Previous;
            state = new UpdateState(active, null, null, rejected);
            WriteState(state);
            started = Start(active);
        }
        using var process = started;
        if (process is null) return 1;

        // Launch promptly. Give a newly activated release a brief health window.
        if (active == state.Current && state.Previous is { } previous && SignedApp(previous, publisher))
        {
            var exited = process.WaitForExitAsync();
            if (await Task.WhenAny(exited, Task.Delay(3500)) == exited && process.ExitCode != 0)
            {
                state = new UpdateState(previous, null, null, active);
                WriteState(state);
                Start(previous)?.Dispose();
                return 0;
            }
        }
        if (active != state.Current)
        {
            state = new UpdateState(active, null, null, state.Current);
            WriteState(state);
        }

        try
        {
            await PrepareUpdate(config, publisher, manifest, state);
        }
        catch
        {
            // Networking and downloads are independent of starting the verified local app.
        }
        return 0;
    }

    private static string AppPath(string version) => Path.Combine(Versions, version, AppExe);

    private static bool VersionId(string? value) =>
        value is not null && Regex.IsMatch(value, @"\A[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}\z") &&
        Version.TryParse(value, out _);

    private static bool IsNewer(string candidate, string current) =>
        VersionId(candidate) && VersionId(current) && Version.Parse(candidate) > Version.Parse(current);

    private static UpdateState ReadState(string installed)
    {
        if (!VersionId(installed)) throw new InvalidDataException();
        if (!File.Exists(StatePath)) return new UpdateState(installed, null, null);
        try
        {
            var state = JsonSerializer.Deserialize<UpdateState>(File.ReadAllBytes(StatePath), JsonOptions);
            if (state is null || !VersionId(state.Current) ||
                state.Previous != null && !VersionId(state.Previous) ||
                state.Staged != null && !VersionId(state.Staged)) return new UpdateState(installed, null, null);
            return IsNewer(installed, state.Current) ? new UpdateState(installed, state.Current, null) : state;
        }
        catch (JsonException)
        {
            return new UpdateState(installed, null, null);
        }
    }

    private static void WriteState(UpdateState state)
    {
        var temporary = StatePath + "." + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllBytes(temporary, JsonSerializer.SerializeToUtf8Bytes(state));
            File.Move(temporary, StatePath, overwrite: true);
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }

    private static bool RunningApp()
    {
        var running = false;
        foreach (var process in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(AppExe)))
        {
            using (process)
            {
                try
                {
                    var path = process.MainModule?.FileName;
                    running |= path?.StartsWith(Versions + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) == true;
                }
                catch (System.ComponentModel.Win32Exception)
                {
                    // Other users' processes are unrelated.
                }
                catch (InvalidOperationException)
                {
                    // The app has already exited.
                }
            }
        }
        return running;
    }

    private static Process? Start(string version) => Process.Start(new ProcessStartInfo
    {
        FileName = AppPath(version),
        WorkingDirectory = Path.GetDirectoryName(AppPath(version))!,
        UseShellExecute = false,
    });

    private static bool SignedApp(string version, X509Certificate2 publisher) =>
        VersionId(version) && VerifyExecutable(AppPath(version), publisher);

    private static bool VerifyExecutable(string path, X509Certificate2 publisher)
    {
        if (!File.Exists(path) || !Authenticode.Verify(path)) return false;
        try
        {
            using var presented = new X509Certificate2(X509Certificate.CreateFromSignedFile(path));
            return CryptographicOperations.FixedTimeEquals(
                presented.GetCertHash(HashAlgorithmName.SHA256), publisher.GetCertHash(HashAlgorithmName.SHA256));
        }
        catch (CryptographicException)
        {
            return false;
        }
    }

    private static async Task<int> PrepareUpdate(Config config, X509Certificate2 publisher, Uri manifest, UpdateState state)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(2));
        using var response = await Http.GetAsync(manifest, HttpCompletionOption.ResponseHeadersRead, timeout.Token);
        response.EnsureSuccessStatusCode();
        var envelopeBytes = await ReadLimited(await response.Content.ReadAsStreamAsync(timeout.Token), 16384, timeout.Token);
        var envelope = JsonSerializer.Deserialize<Envelope>(envelopeBytes, JsonOptions) ?? throw new InvalidDataException();
        var raw = Convert.FromBase64String(envelope.Payload);
        using var signer = publisher.GetRSAPublicKey() ?? throw new InvalidDataException();
        if (!signer.VerifyData(raw, Convert.FromBase64String(envelope.Signature), HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1))
            throw new InvalidDataException();
        var release = JsonSerializer.Deserialize<Release>(raw, JsonOptions) ?? throw new InvalidDataException();
        if (state.Rejected == release.Version || !VersionId(release.Version) || IsNewer(state.Current, release.Version) || IsNewer(config.InstalledVersion, release.Version) ||
            release.Size < 1 || release.Size > MaxArchiveBytes ||
            !Regex.IsMatch(release.Sha256, @"\A[a-fA-F0-9]{64}\z") ||
            !Regex.IsMatch(release.Archive, @"\Ajawafa-windows-[0-9.]+\.zip\z"))
            throw new InvalidDataException();
        if (!string.Equals(release.Archive, $"jawafa-windows-{release.Version}.zip", StringComparison.Ordinal))
            throw new InvalidDataException();
        if (!IsNewer(release.Version, state.Current)) return 0;

        var existing = Path.Combine(Versions, release.Version);
        if (Directory.Exists(existing))
        {
            if (!SignedApp(release.Version, publisher)) throw new InvalidDataException();
            WriteState(state with { Staged = release.Version });
            return 10;
        }
        Directory.CreateDirectory(Versions);
        var temporary = Path.Combine(Root, ".update-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(temporary);
        try
        {
            var archive = Path.Combine(temporary, "update.zip");
            var unpacked = Path.Combine(temporary, "app");
            var asset = new Uri(manifest, release.Archive);
            using var download = await Http.GetAsync(asset, HttpCompletionOption.ResponseHeadersRead, timeout.Token);
            download.EnsureSuccessStatusCode();
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            await using (var source = await download.Content.ReadAsStreamAsync(timeout.Token))
            await using (var sink = File.Create(archive))
            {
                var buffer = new byte[65536];
                long seen = 0;
                int length;
                while ((length = await source.ReadAsync(buffer, timeout.Token)) > 0)
                {
                    seen += length;
                    if (seen > release.Size) throw new InvalidDataException();
                    hash.AppendData(buffer, 0, length);
                    await sink.WriteAsync(buffer.AsMemory(0, length), timeout.Token);
                }
                if (seen != release.Size || !CryptographicOperations.FixedTimeEquals(
                    hash.GetHashAndReset(), Convert.FromHexString(release.Sha256))) throw new InvalidDataException();
            }
            using (var zip = ZipFile.OpenRead(archive))
                if (zip.Entries.Count > 20000 || zip.Entries.Sum(entry => entry.Length) > 2L * 1024 * 1024 * 1024)
                    throw new InvalidDataException();
            ZipFile.ExtractToDirectory(archive, unpacked);
            if (!VerifyExecutable(Path.Combine(unpacked, AppExe), publisher) ||
                !File.Exists(Path.Combine(unpacked, "flutter_windows.dll"))) throw new InvalidDataException();
            Directory.Move(unpacked, existing);
            WriteState(state with { Staged = release.Version });
        }
        finally
        {
            Directory.Delete(temporary, recursive: true);
        }
        return 10;
    }

    private static async Task<byte[]> ReadLimited(Stream stream, int limit, CancellationToken cancellation)
    {
        await using var source = stream;
        using var sink = new MemoryStream();
        var buffer = new byte[4096];
        int length;
        while ((length = await source.ReadAsync(buffer, cancellation)) > 0)
        {
            if (sink.Length + length > limit) throw new InvalidDataException();
            sink.Write(buffer, 0, length);
        }
        return sink.ToArray();
    }
}

internal static class Authenticode
{
    private static readonly Guid Policy = new("00AAC56B-CD44-11D0-8CC2-00C04FC295EE");

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct FileInfo
    {
        public uint Size;
        [MarshalAs(UnmanagedType.LPWStr)] public string Path;
        public IntPtr Handle;
        public IntPtr KnownSubject;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct TrustData
    {
        public uint Size;
        public IntPtr PolicyData, SipData;
        public uint UiChoice, RevocationChecks, UnionChoice;
        public IntPtr File;
        public uint StateAction;
        public IntPtr StateData, Url;
        public uint ProviderFlags, UiContext;
        public IntPtr SignatureSettings;
    }

    [DllImport("wintrust.dll", ExactSpelling = true)]
    private static extern int WinVerifyTrust(IntPtr window, [In] ref Guid action, [In, Out] ref TrustData data);

    internal static bool Verify(string path)
    {
        var info = new FileInfo { Size = (uint)Marshal.SizeOf<FileInfo>(), Path = path };
        var pointer = Marshal.AllocHGlobal(Marshal.SizeOf<FileInfo>());
        try
        {
            Marshal.StructureToPtr(info, pointer, false);
            var data = new TrustData
            {
                Size = (uint)Marshal.SizeOf<TrustData>(), UiChoice = 2, RevocationChecks = 0,
                UnionChoice = 1, File = pointer, StateAction = 0, ProviderFlags = 0x1000,
            };
            var policy = Policy;
            return WinVerifyTrust(new IntPtr(-1), ref policy, ref data) == 0;
        }
        finally
        {
            Marshal.DestroyStructure<FileInfo>(pointer);
            Marshal.FreeHGlobal(pointer);
        }
    }
}
