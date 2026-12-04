using System.Runtime.InteropServices.JavaScript;
using System.Text;

namespace BazaarPlusPlus.Game.CollectionPanel.Data;

internal static partial class CatalogUnicode
{
    internal static string Normalize(string value) =>
        OperatingSystem.IsBrowser() ? NormalizeInBrowser(value) : value.Normalize(NormalizationForm.FormKC);

    [JSImport("normalizeNfkc", "catalogUnicode")]
    private static partial string NormalizeInBrowser(string value);
}
