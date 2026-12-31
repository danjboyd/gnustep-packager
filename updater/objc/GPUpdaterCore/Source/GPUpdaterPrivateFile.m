#import "GPUpdaterPrivateFile.h"
#include <stdlib.h>
#include <string.h>
#if !defined(_WIN32)
#include <unistd.h>
#include <sys/stat.h>
#include <errno.h>
#endif

BOOL GPUpdaterWritePrivateData(NSData *data, NSString *path) {
  if (data == nil || path == nil) return NO;
  NSFileManager *fm = [NSFileManager defaultManager];
  if (![fm createDirectoryAtPath:[path stringByDeletingLastPathComponent]
       withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:NULL]) return NO;
#if !defined(_WIN32)
  char *temporary = strdup([[path stringByAppendingString:@".XXXXXX"] fileSystemRepresentation]);
  if (temporary == NULL) return NO;
  int fd = mkstemp(temporary);
  BOOL ok = fd >= 0;
  const unsigned char *bytes = [data bytes];
  NSUInteger remaining = [data length];
  while (ok && remaining > 0) {
    ssize_t n = write(fd, bytes, remaining);
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) { ok = NO; break; }
    bytes += n; remaining -= n;
  }
  if (fd >= 0 && close(fd) != 0) ok = NO;
  if (ok && rename(temporary, [path fileSystemRepresentation]) != 0) ok = NO;
  if (!ok) unlink(temporary);
  free(temporary);
  return ok;
#else
  // Windows permissions are inherited from its per-user working directory;
  // this change makes no Windows ACL or relaunch-argument qualification claim.
  return [data writeToFile:path atomically:YES];
#endif
}
