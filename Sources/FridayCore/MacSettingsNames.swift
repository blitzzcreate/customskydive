/// Apple keeps renaming the list of apps that may control the Mac.
public enum MacSettingsNames {
    public static func controlList(major: Int, minor: Int) -> String {
        switch (major, minor) {
        case (...26, _): "Accessibility"
        case (27, ..<3): "Device Control and Data Access"
        default: "System & App Protection Override"
        }
    }
}
