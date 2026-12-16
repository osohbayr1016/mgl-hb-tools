using System.Text.Json;
using ModelContextProtocol;

static class Checks
{
    static void Expect(bool condition)
    {
        if (!condition) throw new Exception("Bridge verification failed.");
    }

    static void Reject(Action action)
    {
        try { action(); }
        catch (McpException) { return; }
        throw new Exception("Expected request to be blocked.");
    }

    public static void Run()
    {
        var root = Directory.CreateTempSubdirectory("hb-test-");
        try
        {
            var inbox = root.CreateSubdirectory("requests");
            var results = root.CreateSubdirectory("results");
            var reviews = Path.Combine(root.FullName, "reviews");
            var client = new QueueClient(new Profile(root.FullName, 2027, ["demo"], "testhost"), reviews);
            Reject(() => client.Submit("unlisted", "sample", [], null));
            Reject(() => client.Submit("demo", "sample", ["invalid"], null));
            Reject(() => client.Sync("../demo", 0, default).GetAwaiter().GetResult());
            string job = JsonDocument.Parse(client.Submit("demo", "Туршилт", [], null)).RootElement.GetProperty("job_id").GetString()!;
            string Poll() => client.Sync(job, 0, default).GetAwaiter().GetResult();
            var request = ReviewFiles.Read<JsonElement>(Path.Combine(inbox.FullName, job + ".agent"));
            Expect(request.GetProperty("RevitYear").GetString() == "2027" && request.GetProperty("Prompt").GetString() == "Туршилт");
            Expect(Poll().Contains("submitted"));
            var dir = results.CreateSubdirectory("agent-" + job).FullName;
            void Save(string stage, string? host = "testhost", int count = 1) =>
                File.WriteAllText(Path.Combine(dir, "agent-result.json"), JsonSerializer.Serialize(
                    new Result(stage, null, host, null, "ok", count, count > 0, false, false, null)));
            Save("running");
            Expect(Poll().Contains("running") && !Directory.Exists(reviews));
            Save("failed");
            Expect(Poll().Contains("failed") && !Directory.Exists(reviews));
            Save("ready", "wrong");
            Reject(() => Poll());
            Save("ready", null);
            File.WriteAllText(Path.Combine(dir, "agent-report.txt"), "sample");
            try { Poll(); throw new Exception("Expected missing output."); } catch (FileNotFoundException) { }
            Expect(!Directory.Exists(Path.Combine(reviews, job)));
            File.WriteAllText(Path.Combine(dir, "detached.rvt"), "fake test data");
            string first = Poll();
            Expect(first.Contains("detached.rvt") && Poll() == first);
            File.WriteAllText(Path.Combine(reviews, job, "detached.rvt"), "user changes");
            Reject(() => Poll());
            Console.WriteLine("Offline bridge: request, status, validation, partial publish, download, retry and edited-file protection passed.");
        }
        finally { root.Delete(true); }
    }
}
