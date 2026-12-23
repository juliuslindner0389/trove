import Foundation

extension URL {
    /// The file is known here, but its contents are only in the cloud. Reading it would download it.
    public var isOnlyInCloud: Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }
}
