import Foundation

extension Bundle {
    // SwiftPM makes this accessor only for a target with resources, and this copy has none. Texts that are
    // not found in the main bundle are taken from the code, in English.
    static var module: Bundle { .main }
}
