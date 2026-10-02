using System;
using System.Drawing;
using System.IO;

namespace AesPicker.Tests
{
    /// <summary>Small framework-only smoke harness for the embedded asset loader.</summary>
    public static class PickerAssetTests
    {
        public static int Main(string[] args)
        {
            if (args == null || args.Length < 1) throw new ArgumentException("data root is required");
            string dataRoot = args[0];
            string id = args.Length > 1 ? args[1] : "1F600";
            if (PickerAssets.IsEmbedded) RunEmbedded(dataRoot, id);
            else RunLegacy(dataRoot);
            PickerAssets.Dispose();
            return 0;
        }

        private static void RunEmbedded(string dataRoot, string id)
        {
            string[] lines = PickerAssets.ReadCatalog(dataRoot);
            Equal(3963, lines.Length, "embedded catalog count");
            Bitmap image = PickerAssets.LoadImage(dataRoot, id) as Bitmap;
            if (image == null) throw new InvalidOperationException("embedded image missing");
            try
            {
                Equal(72, image.Width, "embedded image width");
                Equal(72, image.Height, "embedded image height");
                image.GetPixel(0, 0); // force materialization before Dispose().
                PickerAssets.Dispose();
                image.GetPixel(36, 36); // returned bitmap owns its decoded data.
            }
            finally { image.Dispose(); }

            bool rejected = false;
            try { PickerAssets.LoadImage(dataRoot, "../escape"); }
            catch (ArgumentException) { rejected = true; }
            if (!rejected) throw new InvalidOperationException("embedded path ID was accepted");
        }

        private static void RunLegacy(string dataRoot)
        {
            string[] lines = PickerAssets.ReadCatalog(dataRoot);
            if (lines.Length == 0) throw new InvalidOperationException("legacy catalog is empty");
            if (PickerAssets.LoadImage(dataRoot, "missing-fixture") != null)
                throw new InvalidOperationException("missing legacy image did not return null");
            bool rejected = false;
            try { PickerAssets.LoadImage(dataRoot, "..\\escape"); }
            catch (ArgumentException) { rejected = true; }
            if (!rejected) throw new InvalidOperationException("legacy path ID was accepted");
        }

        private static void Equal(int expected, int actual, string name)
        {
            if (expected != actual) throw new InvalidOperationException(name + ": expected " + expected + ", actual " + actual);
        }
    }
}
