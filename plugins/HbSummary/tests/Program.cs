using HbSummary;
using System.Reflection.Metadata;
using System.Reflection.PortableExecutable;

if (Summary.Format("Жишээ", 3, 12, 5) != "Жишээ\nLevels: 3\nSheets: 12\nSelected: 5" ||
    Summary.Format("A", 0, 0, 0) != "A\nLevels: 0\nSheets: 0\nSelected: 0")
    throw new Exception("Unexpected report");

// Verify the real entry point without loading the Autodesk runtime.
using var binary = new PEReader(File.OpenRead(args.Single()));
var metadata = binary.GetMetadataReader();
var command = metadata.TypeDefinitions.Select(h => metadata.GetTypeDefinition(h))
    .Single(t => metadata.GetString(t.Namespace) == "HbSummary" && metadata.GetString(t.Name) == "Command");
var interfaces = command.GetInterfaceImplementations()
    .Select(h => metadata.GetInterfaceImplementation(h).Interface)
    .Where(i => i.Kind == HandleKind.TypeReference)
    .Select(i => metadata.GetTypeReference((TypeReferenceHandle)i));
if (!interfaces.Any(i => metadata.GetString(i.Namespace) == "Autodesk.Revit.UI" &&
                         metadata.GetString(i.Name) == "IExternalCommand"))
    throw new Exception("Missing Revit entry point");
Console.WriteLine("HbSummary: report and compiled IExternalCommand passed.");
