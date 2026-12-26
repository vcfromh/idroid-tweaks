# iDroid tweaks

Build tweaks against the iPhoneOS SDK in GitHub Actions (macOS runner) and package them as rootless .deb files.

## FPPersonaBypass

fileproviderd exits with status 1 when -[NSError fp_isFileProviderInternalError:] returns YES for NSFileProviderInternalErrorDomain code 18 (persona changed since start). This tweak replaces that method and returns NO for code 18.

Build: Actions -> build-fppersona -> Run workflow, or push to main.
## BirdACLFix

Interposes ACL setters in `bird` (`com.apple.iCloudDriveCore`) so they return success under iDroid.

Build: Actions -> build-birdaclfix -> Run workflow, or push to `main`.
