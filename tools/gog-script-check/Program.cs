using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;

// Offline comparison only. Never run against or deploy to a game directory.
// The input contains exactly a copied plist, stock cache and .reds sources.
const string Info = "Cyberpunk2077.app/Contents/Info.plist";
const string Cache = "r6/cache/final.redscripts";
const string Stock = "09c2dc05cc6bde0e29393d5b1cb1e22e7484a20727ab58125797f4cc735701eb";
string[] roots = ["r6/scripts/", "red4ext/plugins/NightCityRuntime/scripts/"];
DirectoryInfo? pending = null;

try
{
    if (args.Length != 1) throw new ArgumentException("Expected one disposable GOG script fixture.");
    var input = new DirectoryInfo(args[0]);
    var files = new List<string>();
    void Visit(DirectoryInfo dir)
    {
        if (dir.LinkTarget != null) throw new IOException("Linked directory refused.");
        foreach (var item in dir.EnumerateFileSystemInfos())
        {
            if (item.LinkTarget != null) throw new IOException("Linked input refused.");
            var path = Path.GetRelativePath(input.FullName, item.FullName);
            if (item is DirectoryInfo subdir)
            {
                var prefix = path + "/";
                if (!Info.StartsWith(prefix, StringComparison.Ordinal) && !Cache.StartsWith(prefix, StringComparison.Ordinal)
                    && !roots.Any(r => r.StartsWith(prefix, StringComparison.Ordinal) || prefix.StartsWith(r, StringComparison.Ordinal)))
                    throw new IOException($"Unexpected fixture directory: {path}");
                Visit(subdir);
            }
            else if (path == Info || path == Cache || (path.EndsWith(".reds", StringComparison.Ordinal)
                && roots.Any(r => path.StartsWith(r, StringComparison.Ordinal)))) files.Add(path);
            else throw new IOException($"Unexpected fixture file: {path}");
        }
    }
    Visit(input);
    if (!files.Contains(Info) || !files.Contains(Cache) || !files.Any(p => p.StartsWith(roots[0], StringComparison.Ordinal)))
        throw new IOException("Missing copied GOG metadata, stock cache or script sources.");

    pending = Directory.CreateTempSubdirectory("nightcity-gog-scripts-");
    var copy = pending.FullName;
    foreach (var path in files)
    {
        var target = Path.Combine(copy, path);
        Directory.CreateDirectory(Path.GetDirectoryName(target)!);
        File.Copy(Path.Combine(input.FullName, path), target);
    }
    var start = new ProcessStartInfo("/usr/bin/plutil") { UseShellExecute = false, RedirectStandardOutput = true };
    foreach (var arg in new[] { "-convert", "json", "-o", "-", Path.Combine(copy, Info) }) start.ArgumentList.Add(arg);
    using var process = Process.Start(start)!;
    var json = process.StandardOutput.ReadToEnd();
    process.WaitForExit();
    if (process.ExitCode != 0) throw new IOException("Invalid copied Info.plist.");
    using var plist = JsonDocument.Parse(json);
    var meta = plist.RootElement;
    if (meta.GetProperty("CFBundleIdentifier").GetString() != "com.cdprojektred.cyberpunk.gog"
        || meta.GetProperty("CFBundleShortVersionString").GetString() != "2.5.1"
        || meta.GetProperty("CFBundleVersion").GetString() != "5832355")
        throw new IOException("Expected GOG 2.5.1 build 5832355.");
    using var stock = File.OpenRead(Path.Combine(copy, Cache));
    if (!Convert.ToHexString(SHA256.HashData(stock)).Equals(Stock, StringComparison.OrdinalIgnoreCase))
        throw new IOException("The copied stock script cache does not match GOG 2.5.1.");

    var plan = NightCityModCompatibility.Plan(Path.Combine(copy, roots[0]), "2.5.1");
    NightCityModCompatibility.Apply(plan);
    Console.WriteLine(JsonSerializer.Serialize(new { copy, updated = plan.Count }));
    pending = null;
    return 0;
}
catch (Exception error)
{
    Console.Error.WriteLine(error.Message);
    return 2;
}
finally
{
    pending?.Delete(recursive: true);
}
