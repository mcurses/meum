// A transcript path comes from a hook's payload or a saved snapshot: meum reads it only when it is a regular file
// (opening a named pipe would block, a device never ends, and opening some devices has an effect). The path's last
// part is looked at without following it, so nothing but a regular file is ever opened; folders above it may be
// symlinks (a home or profile folder often is). The open doesn't follow a symlink either and is checked again on the
// descriptor, so the file can't be swapped between the look and the read.
import Foundation

enum TranscriptFile {
    static func open(_ path: String) -> FileHandle? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { close(fd); return nil }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}
