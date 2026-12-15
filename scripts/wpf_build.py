"""Inputs shared by the two independent WPF assemblies."""


def wpf_inputs(root, compiler, window):
    views = root / 'native/views'
    code = [root / 'native/shared/Desktop.cs', views / 'Palette.cs']
    if window == 'Picker':
        code.append(views / 'Tray.cs')
    markup = [views / 'Theme.xaml', views / (window + '.xaml')]
    args = ['/codepage:65001', '/lib:' + str(compiler.parent / 'WPF'),
            '/r:PresentationCore.dll', '/r:PresentationFramework.dll', '/r:WindowsBase.dll',
            '/r:System.Web.Extensions.dll', '/r:System.Xaml.dll',
            *[f'/resource:{item},Aes.{item.name}' for item in markup]]
    return code, args, markup
