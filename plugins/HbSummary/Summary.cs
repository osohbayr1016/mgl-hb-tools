namespace HbSummary;

public static class Summary
{
    public static string Format(string title, int levels, int sheets, int selected) =>
        $"{title}\nLevels: {levels}\nSheets: {sheets}\nSelected: {selected}";
}
