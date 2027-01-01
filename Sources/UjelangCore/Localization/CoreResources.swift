import Foundation

/// Access to UjelangCore's resource bundle (string catalog) from other modules and tests.
public enum CoreResources {
    public static var bundle: Bundle { .module }
}
