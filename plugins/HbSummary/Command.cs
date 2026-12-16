using Autodesk.Revit.Attributes;
using Autodesk.Revit.DB;
using Autodesk.Revit.UI;

namespace HbSummary;

[Transaction(TransactionMode.ReadOnly)]
public sealed class Command : IExternalCommand
{
    public Result Execute(ExternalCommandData data, ref string message, ElementSet elements)
    {
        var active = data.Application.ActiveUIDocument;
        if (active is null)
        {
            message = "Open a project to run this command.";
            return Result.Cancelled;
        }

        var doc = active.Document;
        int Count(Type type)
        {
            using var collector = new FilteredElementCollector(doc);
            return collector.OfClass(type).GetElementCount();
        }

        string report = Summary.Format(doc.Title, Count(typeof(Level)), Count(typeof(ViewSheet)),
            active.Selection.GetElementIds().Count);
        TaskDialog.Show("HbSummary", report);
        return Result.Succeeded;
    }
}
