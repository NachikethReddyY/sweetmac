# Mac Care

Choose Mac Care on the Sweetmac shelf or right-click its menu bar icon. Scan Mac runs the following checks in order. The overview uses Downloads until you choose another folder in Storage or Duplicates.

- **Cleanup** lists regular files in user caches, logs and Xcode DerivedData older than 30 days, and npm cache entries older than 60 days. The age refers to the file's last modification. An old file may still be needed. Close apps and review paths before moving anything.
- **Storage** measures logical file sizes in the chosen folder and groups them by the first subfolder. Click a bar segment or use the group picker to filter. The magnifier reveals an item in Finder. Hidden files, packages, symbolic links, files with multiple hard links and items marked as ubiquitous are excluded. File permissions and cloud storage can make the inventory incomplete. Logical size differs from physical space reclaimed on APFS.
- **Duplicates** groups by size and compares SHA-256 digests of readable files. One path in each group is reserved. The other paths are selectable. The files are compared again before a duplicate moves to Trash.
- **Protection** requests Gatekeeper assessments for top-level apps in /Applications and ~/Applications. Rejections and incomplete checks need review. This is a trust check and cannot establish that a Mac is malware-free. A separate folder scan is available with Homebrew ClamAV and a current signature database. Maintain signatures with freshclam. Sweetmac never removes flagged apps or files automatically.
- **Updates** queries Homebrew, macOS Software Update and the optional mas command-line tool. It can upgrade a selected formula, cask or App Store app using its package manager. The App Store and System Settings links handle interactive and OS updates. Package managers may refresh metadata during checks, install dependencies during upgrades or require interactive authorization. Standalone apps without an integrated update source are outside this check.

Every scan starts with an empty selection. Review the exact list before moving files to Trash. Changed and inaccessible files are skipped. The Restore button uses an in-memory list covering all moves in the current session. Restore skips changed files, missing original directories and name conflicts. After quitting, use Finder to recover files still in Trash. Sweetmac does not empty Trash.

The design references were [rdisk](https://github.com/1bye/rdisk) and [Vorssaint](https://github.com/vorssaint/vorssaint-utils). The Swift implementation runs independently of both projects.
