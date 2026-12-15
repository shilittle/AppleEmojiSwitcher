// 主题画笔切换：业务层把 Theme.xaml 字典和明暗标志传入即可。
using System.Windows;
using System.Windows.Media;

namespace AppleEmoji.UI
{
    internal static class Palette
    {
        internal static void Apply(ResourceDictionary resources, bool dark)
        {
            if (dark)
            {
                Set(resources, "AppBackgroundBrush",   "#1F1D1A");
                Set(resources, "SurfaceBrush",         "#2B2925");
                Set(resources, "SurfaceAltBrush",      "#35322D");
                Set(resources, "BorderBrush",          "#45413A");
                Set(resources, "BorderStrongBrush",    "#59544C");
                Set(resources, "TextBrush",            "#F1EEE9");
                Set(resources, "TextSecondaryBrush",   "#B7B1A8");
                Set(resources, "TextFaintBrush",       "#8C867D");
                Set(resources, "AccentBrush",          "#FFC531");
                Set(resources, "AccentHoverBrush",     "#FFD15A");
                Set(resources, "AccentPressedBrush",   "#F0B91B");
                Set(resources, "AccentTextBrush",      "#2E2504");
                Set(resources, "AccentSoftBrush",      "#4A3D1B");
                Set(resources, "AccentSoftHoverBrush", "#574823");
            }
            else
            {
                Set(resources, "AppBackgroundBrush",   "#F5F3EF");
                Set(resources, "SurfaceBrush",         "#FFFFFF");
                Set(resources, "SurfaceAltBrush",      "#EDEBE6");
                Set(resources, "BorderBrush",          "#E1DDD5");
                Set(resources, "BorderStrongBrush",    "#C6C0B6");
                Set(resources, "TextBrush",            "#26231E");
                Set(resources, "TextSecondaryBrush",   "#6B655C");
                Set(resources, "TextFaintBrush",       "#989186");
                Set(resources, "AccentBrush",          "#FFC531");
                Set(resources, "AccentHoverBrush",     "#F2B90F");
                Set(resources, "AccentPressedBrush",   "#DEA300");
                Set(resources, "AccentTextBrush",      "#33280A");
                Set(resources, "AccentSoftBrush",      "#FCEFC8");
                Set(resources, "AccentSoftHoverBrush", "#F9E5A8");
            }
        }

        private static void Set(ResourceDictionary resources, string key, string color)
        {
            SolidColorBrush brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(color));
            brush.Freeze();
            resources[key] = brush;
        }
    }
}
