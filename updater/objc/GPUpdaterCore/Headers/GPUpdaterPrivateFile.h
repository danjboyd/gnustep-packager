#import <Foundation/Foundation.h>

// Replaces the file atomically. Except on Windows, only the user can read it.
BOOL GPUpdaterWritePrivateData(NSData *data, NSString *path);
