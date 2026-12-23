using System.Reflection;
using Microsoft.Extensions.Logging;

namespace PleaseTweakWindows.Services;

public sealed class ResourceExtractor
{
    internal const string InUseMarker = ".in-use";

    private readonly ILogger<ResourceExtractor> _logger;
    private readonly string _commonAppData;
    private string? _scriptsDirectory;
    // Kept open while this instance uses its folder, so that another instance does not take it for a leftover.
    private FileStream? _inUse;
    private readonly object _lock = new();

    public ResourceExtractor(ILoggerFactory loggerFactory)
        : this(loggerFactory, Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData))
    {
    }

    // Tests extract below a folder of their own.
    internal ResourceExtractor(ILoggerFactory loggerFactory, string commonAppData)
    {
        _logger = loggerFactory.CreateLogger<ResourceExtractor>();
        _commonAppData = commonAppData;
    }

    public string PrepareScriptsPath()
    {
        lock (_lock)
        {
            if (_scriptsDirectory != null)
                return _scriptsDirectory;

            RemoveLeftovers();
            // Execute only scripts embedded in this build, never loose files beside the EXE.
            _logger.LogInformation("Extracting scripts from embedded resources");
            var directory = AppPaths.CreateScriptsDirectory(_commonAppData);
            try
            {
                _inUse = new FileStream(
                    Path.Combine(directory, InUseMarker), FileMode.CreateNew, FileAccess.Write, FileShare.None);
                ExtractFromEmbeddedResources(directory);
                Directory.CreateDirectory(Path.Combine(directory, ".runtime"));
            }
            catch
            {
                try { ReleaseAndDelete(directory); }
                catch (Exception ex) { _logger.LogDebug(ex, "Cleanup after extraction failure failed"); }
                throw;
            }
            _scriptsDirectory = directory;
            return directory;
        }
    }

    public void Cleanup()
    {
        lock (_lock)
        {
            if (_scriptsDirectory == null) return;
            try
            {
                ReleaseAndDelete(_scriptsDirectory);
                _logger.LogDebug("Cleaned up the scripts directory: {Dir}", _scriptsDirectory);
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Could not remove the scripts directory; the next start tries again: {Dir}", _scriptsDirectory);
            }
            _scriptsDirectory = null;
        }
    }

    // A crash, or a tool still running at exit, leaves the folder of an earlier run behind.
    private void RemoveLeftovers()
    {
        try
        {
            foreach (var directory in AppPaths.GetScriptsDirectories(_commonAppData))
            {
                try
                {
                    // Another account could have put a link in any other folder and steered the delete through it.
                    if (!AppPaths.IsAdminOnlyDirectory(directory)) continue;
                    // Throws while the instance that owns the folder is running.
                    using (new FileStream(
                        Path.Combine(directory, InUseMarker), FileMode.Open, FileAccess.Read, FileShare.None)) { }
                    DeleteScripts(directory);
                    _logger.LogInformation("Removed the scripts directory of an earlier run: {Dir}", directory);
                }
                catch (Exception ex) { _logger.LogDebug(ex, "Kept the scripts directory {Dir}", directory); }
            }
        }
        catch (Exception ex) { _logger.LogDebug(ex, "Could not look for scripts directories of earlier runs"); }
    }

    private void ReleaseAndDelete(string directory)
    {
        _inUse?.Dispose();
        _inUse = null;
        if (Directory.Exists(directory))
            DeleteScripts(directory);
    }

    // The marker goes last: when a file is still in use, the next start finds the marker and tries again.
    private static void DeleteScripts(string directory)
    {
        foreach (var entry in new DirectoryInfo(directory).GetFileSystemInfos())
        {
            if (entry is DirectoryInfo folder)
                folder.Delete(recursive: true);
            else if (entry.Name != InUseMarker)
                entry.Delete();
        }
        Directory.Delete(directory, recursive: true);
    }

    private void ExtractFromEmbeddedResources(string targetDir)
    {
        var assembly = Assembly.GetExecutingAssembly();
        var allNames = assembly.GetManifestResourceNames();

        var indexResourceName = allNames
            .FirstOrDefault(n => n.EndsWith("index.txt", StringComparison.OrdinalIgnoreCase));

        if (indexResourceName == null)
            throw new InvalidOperationException("Script manifest not found: index.txt");

        using var indexStream = assembly.GetManifestResourceStream(indexResourceName)
            ?? throw new InvalidOperationException("Script manifest not found: index.txt");
        using var reader = new StreamReader(indexStream);

        string? line;
        while ((line = reader.ReadLine()) != null)
        {
            if (string.IsNullOrWhiteSpace(line)) continue;
            ExtractSingleResource(assembly, allNames, line.Trim(), targetDir);
        }
    }

    // Map an index path to its MSBuild embedded-resource suffix.
    internal static string ComputeResourceSuffix(string relativePath) =>
        "Scripts." + relativePath
            .Replace('/', '.')
            .Replace('\\', '.')
            .Replace(' ', '_');

    // Check whether a destination is contained within the base directory.
    internal static bool IsWithinDirectory(string baseDir, string destination)
    {
        var rel = Path.GetRelativePath(Path.GetFullPath(baseDir), Path.GetFullPath(destination));
        return !rel.StartsWith("..", StringComparison.Ordinal) && !Path.IsPathRooted(rel);
    }

    private void ExtractSingleResource(Assembly assembly, string[] allNames, string relativePath, string targetDir)
    {
        var msbuildSuffix = ComputeResourceSuffix(relativePath);

        var resourceName = allNames.FirstOrDefault(n =>
            n.EndsWith(msbuildSuffix, StringComparison.OrdinalIgnoreCase));

        if (resourceName == null)
        {
            _logger.LogError("Missing embedded resource for: {Path} (looked for suffix: {Suffix})", relativePath, msbuildSuffix);
            throw new InvalidOperationException($"Missing embedded resource: {relativePath}");
        }

        using var stream = assembly.GetManifestResourceStream(resourceName)
            ?? throw new InvalidOperationException($"Missing embedded resource: {resourceName}");

        var destination = Path.Combine(targetDir, relativePath.Replace('/', Path.DirectorySeparatorChar));

        // Reject manifest paths that escape the protected extraction directory.
        if (!IsWithinDirectory(targetDir, destination))
            throw new InvalidOperationException(
                $"Refusing to extract '{relativePath}' outside the scripts directory.");

        var parentDir = Path.GetDirectoryName(destination);
        if (parentDir != null)
            Directory.CreateDirectory(parentDir);

        using var fileStream = File.Create(destination);
        stream.CopyTo(fileStream);
    }
}
