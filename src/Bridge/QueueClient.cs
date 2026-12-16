using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using ModelContextProtocol;

record Profile(string Mailbox, int Year, string[] Models, string? ExpectedHost)
{
    public static Profile Load(string file)
    {
        var value = ReviewFiles.Read<Profile>(file);
        var parts = value.Mailbox?.Split('\\');
        if (parts is not ["", "", _, _, ..] || !Regex.IsMatch(parts[2], @"\A[a-zA-Z0-9][a-zA-Z0-9_.-]*\z") ||
            parts.Skip(3).Any(part => !Regex.IsMatch(part, @"\A[\p{L}0-9_$-][\p{L}0-9_$ .-]*\z") || part.EndsWith('.') || part.EndsWith(' ')) ||
            value.Year is < 2024 or > 2027 || value.Models is not { Length: > 0 } ||
            value.Models.Any(m => m is null || !Regex.IsMatch(m, @"\A[a-z0-9][a-z0-9-]{0,39}\z")) ||
            value.Models.Distinct().Count() != value.Models.Length)
            throw new McpException("Invalid client.json. Use your assigned UNC folder, year and model keys.");
        return value;
    }
}

record Result(string Stage, string? Progress, string? WorkerHost, string? SnapshotUtc, string? Answer,
    int Committed, bool? HasRvt, bool? HasPreview, bool WallElevation, string? Usage);

static class ReviewFiles
{
    public static void Plain(string path, bool directory)
    {
        var flags = File.GetAttributes(path);
        if (flags.HasFlag(FileAttributes.ReparsePoint) || flags.HasFlag(FileAttributes.Directory) != directory)
            throw new McpException("Unexpected file type or link.");
    }

    public static void DirectoryTree(string path)
    {
        for (var dir = new DirectoryInfo(path); dir != null; dir = dir.Parent) Plain(dir.FullName, true);
    }

    public static T Read<T>(string path)
    {
        Plain(path, false);
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
        if (stream.Length > 262144) throw new McpException("Unexpected metadata size.");
        using var reader = new StreamReader(stream, Encoding.UTF8);
        return JsonSerializer.Deserialize<T>(reader.ReadToEnd(), new JsonSerializerOptions { PropertyNameCaseInsensitive = true, MaxDepth = 16 })
            ?? throw new McpException("Invalid JSON.");
    }

    static string Hash(string path)
    {
        Plain(path, false);
        using var input = File.OpenRead(path);
        return Convert.ToHexString(SHA256.HashData(input));
    }

    public static object[] Download(string source, string destination, List<string> names, CancellationToken stop)
    {
        var parent = Path.GetDirectoryName(destination)!;
        Directory.CreateDirectory(parent);
        DirectoryTree(parent);
        const string manifest = "sha256.json";
        Dictionary<string,string> hashes = new();
        if (Directory.Exists(destination))
        {
            DirectoryTree(destination);
            hashes = Read<Dictionary<string,string>>(Path.Combine(destination, manifest));
            if (hashes.Count != names.Count || names.Any(n => !hashes.TryGetValue(n, out var h) || Hash(Path.Combine(destination,n)) != h))
                throw new McpException("Review changed locally. Preserve it elsewhere before syncing the same job again.");
        }
        else
        {
            var staging = Path.Combine(parent, ".partial-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(staging);
            try
            {
                foreach (var name in names)
                {
                    var from = Path.Combine(source, name);
                    var to = Path.Combine(staging, name);
                    Plain(from, false);
                    using var input = File.OpenRead(from);
                    if (input.Length == 0) throw new McpException("Empty review file.");
                    using var digest = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                    using (var output = new FileStream(to, FileMode.CreateNew, FileAccess.Write))
                    {
                        var buffer = new byte[1024 * 1024];
                        int count;
                        while ((count = input.Read(buffer)) > 0)
                        {
                            stop.ThrowIfCancellationRequested();
                            output.Write(buffer, 0, count);
                            digest.AppendData(buffer, 0, count);
                        }
                    }
                    var hash = Convert.ToHexString(digest.GetHashAndReset());
                    if (Hash(to) != hash) throw new McpException("Review checksum mismatch.");
                    hashes[name] = hash;
                }
                File.WriteAllText(Path.Combine(staging, manifest), JsonSerializer.Serialize(hashes));
                Directory.Move(staging, destination);
            }
            finally
            {
                if (Directory.Exists(staging)) Directory.Delete(staging, true);
            }
        }
        return names.Select(n => (object)new {path = Path.Combine(destination,n), sha256 = hashes[n]}).ToArray();
    }
}

sealed class QueueClient(Profile profile, string reviews)
{
    string Inbox => Path.Combine(profile.Mailbox, "requests");
    string Results => Path.Combine(profile.Mailbox, "results");
    public static QueueClient Configured()
    {
        var root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "HBTools");
        var file = Path.Combine(root, "client.json");
        if (!File.Exists(file)) throw new McpException("Remote access unconfigured. Use hb.cmd connect with an administrator-issued profile.");
        return new QueueClient(Profile.Load(file), Path.Combine(root, "Reviews"));
    }
    public string Models()
    {
        ReviewFiles.DirectoryTree(Inbox);
        ReviewFiles.DirectoryTree(Results);
        return JsonSerializer.Serialize(new { models = profile.Models, revit_year = profile.Year.ToString(),
            mailbox_accessible = true, worker_status = "unknown", central_sync = false });
    }

    static bool ValidId(string? id) => id is { Length: >=12 and <=100 } && id.All(c => char.IsLetterOrDigit(c) || c is '-' or ':');

    public string Submit(string model, string prompt, string[] selection, string? view)
    {
        if (!profile.Models.Contains(model) || string.IsNullOrWhiteSpace(prompt) || prompt.Trim().Length < 3 || prompt.Length > 6000 ||
            selection.Length > 40 || selection.Any(id => !ValidId(id)) || view != null && !ValidId(view))
            throw new McpException("Check model, prompt (3–6000 characters), selection and view.");
        Models();
        string job = $"{Guid.NewGuid():N}.{model}";
        string temp = Path.Combine(Inbox, job + ".tmp");
        try
        {
            using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write))
                JsonSerializer.Serialize(stream, new { Prompt = prompt, RevitYear = profile.Year.ToString(), Selection = selection, ViewUniqueId = view });
            File.Move(temp, Path.Combine(Inbox, job + ".agent"));
        }
        catch (IOException)
        {
            throw new McpException($"Delivery uncertain. Check revit_sync for {job} before retrying.");
        }
        return JsonSerializer.Serialize(new { job_id = job, stage = "submitted", central_sync = false });
    }

    public async Task<string> Sync(string job, int wait, CancellationToken stop)
    {
        if (wait is < 0 or > 20 || job is null || !Regex.IsMatch(job, @"\A[0-9a-f]{32}\.[a-z0-9][a-z0-9-]{0,39}\z") ||
            !profile.Models.Contains(job[33..])) throw new McpException("Invalid job or wait time.");
        Models();
        var source = Path.Combine(Results, "agent-" + job);
        var until = Environment.TickCount64 + wait * 1000;
        while (true)
        {
            stop.ThrowIfCancellationRequested();
            Result? result = null;
            if (Directory.Exists(source))
            {
                ReviewFiles.Plain(source, true);
                var file = Path.Combine(source, "agent-result.json");
                if (File.Exists(file)) result = ReviewFiles.Read<Result>(file);
            }
            if (result == null && !File.Exists(Path.Combine(Inbox, job + ".agent")))
                throw new McpException("Job unavailable. Confirm the ID and retry sync, not submit.");
            if (result?.WallElevation == true || (result?.WorkerHost != null && profile.ExpectedHost != null &&
                !string.Equals(result.WorkerHost, profile.ExpectedHost, StringComparison.OrdinalIgnoreCase)))
                throw new McpException("Unexpected worker or result type.");
            string stage = result?.Stage ?? "submitted";
            if (stage is not ("submitted" or "queued" or "running" or "ready" or "failed" or "cancelled"))
                throw new McpException("Invalid job stage.");
            var left = until - Environment.TickCount64;
            if ((stage is "submitted" or "queued" or "running") && left > 0)
            {
                await Task.Delay((int)Math.Min(left, 1500), stop);
                continue;
            }
            object[] files = [];
            if (result is { Stage: "ready" })
            {
                if (result.Committed < 0 || result.HasRvt != (result.Committed > 0) || result.HasPreview == null)
                    throw new McpException("Inconsistent review result.");
                var names = new List<string> { "agent-report.txt" };
                if (result.HasRvt == true) names.Add("detached.rvt");
                if (result.HasPreview == true) names.Add("preview.png");
                files = ReviewFiles.Download(source, Path.Combine(reviews, job), names, stop);
            }
            return JsonSerializer.Serialize(new {job_id = job, stage, worker_host = result?.WorkerHost, snapshot_utc = result?.SnapshotUtc,
                progress = result?.Progress, answer = result?.Answer, committed_in_copy = stage == "ready" ? result!.Committed : 0,
                usage = result?.Usage, central_sync = false, files});
        }
    }
}
