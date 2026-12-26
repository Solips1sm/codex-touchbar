#import <Foundation/Foundation.h>
#include <sqlite3.h>
#include <time.h>

#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>

// Only keep lifecycle state, pending question IDs and a cursor. Never store message text.
@interface BarTurn : NSObject {
    ino_t _inode;
    off_t _cursor;
    NSString *_state;
    NSMutableSet<NSString *> *_questions;
}
- (NSString *)read:(const char *)path unread:(BOOL)unread;
@end

@implementation BarTurn
- (void)consume:(const char *)line length:(size_t)n {
    const char *payload=memmem(line,MIN(n,180),"\"payload\":{",11);
    if (!payload) return;
    const char *p=payload+11;
    size_t len=line+n-p;
#define PREFIX(s) (len>=sizeof(s)-1 && !memcmp(p,s,sizeof(s)-1))
    if ((!_state || [_state isEqual:@"Needs attention"]) && (PREFIX("\"type\":\"reasoning\"") || PREFIX("\"type\":\"custom_tool_call\"") || PREFIX("\"type\":\"function_call\"")))
        _state=@"Working";
    if (PREFIX("\"type\":\"task_started\"")) {
        _state=@"Working";
        [_questions removeAllObjects];
    } else if (PREFIX("\"type\":\"task_complete\"") || PREFIX("\"type\":\"turn_aborted\"")) {
        _state=PREFIX("\"type\":\"task_complete\"") ? @"Done" : @"Needs attention";
        [_questions removeAllObjects];
    } else if (PREFIX("\"type\":\"error\"")) {
        _state=@"Needs attention";
    } else if (PREFIX("\"type\":\"function_call\"") || PREFIX("\"type\":\"message\"") ||
               (_questions.count && PREFIX("\"type\":\"function_call_output\""))) {
        BOOL reply=PREFIX("\"type\":\"message\"");
        if (reply && !memmem(p,MIN(len,1024),"<send_user_message_question_reply>",34)) return;
        if (!_questions.count && !memmem(p,len,"\"name\":\"request_user_input",26)) return;
        NSDictionary *v=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:n] options:0 error:nil][@"payload"];
        NSString *call=v[@"call_id"];
        if (reply && [v[@"role"] isEqual:@"user"]) {
            for (NSString *key in _questions.allObjects)
                if (memmem(p,len,key.UTF8String,strlen(key.UTF8String))) [_questions removeObject:key];
        } else if ([call isKindOfClass:NSString.class] && call.length) {
            if ([v[@"name"] isEqual:@"request_user_input_async"]) [_questions addObject:call];
            if ([v[@"name"] isEqual:@"request_user_input"]) [_questions addObject:[@"sync:" stringByAppendingString:call]];
            if ([v[@"type"] isEqual:@"function_call_output"]) [_questions removeObject:[@"sync:" stringByAppendingString:call]];
        }
    }
#undef PREFIX
}
- (NSString *)read:(const char *)path unread:(BOOL)unread {
    struct stat st;
    if (!path || stat(path,&st) || !S_ISREG(st.st_mode)) return unread ? @"Needs attention":@"Unknown";
    if (_inode!=st.st_ino || _cursor>st.st_size) {
        _state=nil; _cursor=0; _inode=st.st_ino; _questions=[NSMutableSet set];
    }
    if (st.st_size>_cursor) {
        int fd=open(path,O_RDONLY|O_CLOEXEC);
        if (fd<0) return @"Unknown";
        // Search backwards on first use. Most completed chats end in a small terminal event.
        off_t start=_cursor ?: MAX(0,st.st_size-32768);
        NSMutableData *data=[NSMutableData data];
        while (YES) {
            off_t end=st.st_size-data.length;
            size_t count=end-start;
            NSMutableData *block=[NSMutableData dataWithLength:count];
            if (pread(fd,block.mutableBytes,count,start)!=(ssize_t)count) { close(fd); return @"Unknown"; }
            [block appendData:data]; data=block;
            if (_cursor || !start || data.length>=16*1024*1024 ||
                memmem(data.bytes,data.length,"\"payload\":{\"type\":\"task_",24) ||
                memmem(data.bytes,data.length,"\"payload\":{\"type\":\"turn_aborted\"",32)) break;
            start=MAX(0,start-(off_t)data.length*3);
        }
        close(fd);
        const char *base=data.bytes,*end=base+data.length,*line=base;
        while (line<end) {
            const char *nl=memchr(line,'\n',end-line);
            if (!nl) break;
            if (line!=base || start==_cursor) [self consume:line length:nl-line];
            line=nl+1;
        }
        _cursor=start+(line-base);
    }
    if (_questions.count) return @"Needs attention";
    // An unread completed response is still done. Read receipts never override a turn.
    return _state ?: (unread ? @"Needs attention" : @"Unknown");
}
@end

static id ReadJSON(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    if (!data) return nil;
    id value = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:nil];
    return value;
}

static NSString *Text(id value, NSString *fallback) {
    return [value isKindOfClass:NSString.class] ? value : fallback;
}

NSDictionary *BarCatalog(void) {
    @autoreleasepool {
        NSString *home = NSHomeDirectory();
        NSString *statePath = [home stringByAppendingPathComponent:@".codex/.codex-global-state.json"];
        // The large preferences file changes independently of thread recency.
        static NSDictionary *cachedPreferences;
        static NSDate *stamp;
        NSDate *date=[NSFileManager.defaultManager attributesOfItemAtPath:statePath error:nil].fileModificationDate;
        if (!cachedPreferences || ![stamp isEqual:date]) {
            NSDictionary *next=ReadJSON(statePath);
            if ([next isKindOfClass:NSDictionary.class]) { cachedPreferences=next; stamp=date; }
        }
        NSDictionary *prefs=cachedPreferences;
        if (![prefs isKindOfClass:NSDictionary.class]) prefs = @{};

        NSDictionary *localProjects = [prefs[@"local-projects"] isKindOfClass:NSDictionary.class]
            ? prefs[@"local-projects"] : @{};
        NSDictionary *assignments = [prefs[@"thread-project-assignments"] isKindOfClass:NSDictionary.class]
            ? prefs[@"thread-project-assignments"] : @{};
        NSDictionary *customOrders = [prefs[@"sidebar-project-thread-orders"] isKindOfClass:NSDictionary.class]
            ? prefs[@"sidebar-project-thread-orders"] : @{};
        NSDictionary *readState = [prefs[@"electron-thread-read-state-v1"] isKindOfClass:NSDictionary.class]
            ? prefs[@"electron-thread-read-state-v1"] : @{};

        NSMutableSet<NSString *> *unread = [NSMutableSet set];
        NSDictionary *users = [readState[@"unreadByIdentity"] isKindOfClass:NSDictionary.class]
            ? readState[@"unreadByIdentity"] : @{};
        for (id hosts in users.allValues) {
            if (![hosts isKindOfClass:NSDictionary.class]) continue;
            for (id conversations in [hosts allValues]) {
                if (![conversations isKindOfClass:NSArray.class]) continue;
                for (id conversation in conversations) {
                    if ([conversation isKindOfClass:NSString.class]) [unread addObject:conversation];
                }
            }
        }

        NSMutableDictionary<NSString *, NSString *> *namesByProject = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, NSString *> *projectByRoot = [NSMutableDictionary dictionary];
        NSMutableArray<NSString *> *projectIDs = [NSMutableArray array];
        id rawOrder = prefs[@"project-order"];
        if ([rawOrder isKindOfClass:NSArray.class]) {
            for (id projectID in rawOrder) {
                if ([projectID isKindOfClass:NSString.class] && localProjects[projectID] &&
                    ![projectIDs containsObject:projectID]) [projectIDs addObject:projectID];
            }
        }
        for (NSString *projectID in localProjects) {
            id project = localProjects[projectID];
            if (![project isKindOfClass:NSDictionary.class]) continue;
            if (![projectIDs containsObject:projectID]) [projectIDs addObject:projectID];
            namesByProject[projectID] = Text(project[@"name"], @"Project");
            id roots = project[@"rootPaths"];
            if ([roots isKindOfClass:NSArray.class]) {
                for (id root in roots) if ([root isKindOfClass:NSString.class]) projectByRoot[root] = projectID;
            }
        }

        NSString *dbPath = [home stringByAppendingPathComponent:@".codex/state_5.sqlite"];
        sqlite3 *db = NULL;
        NSMutableArray *chats = [NSMutableArray array];
        static NSMutableDictionary<NSString *,BarTurn *> *turns;
        if (!turns) turns=[NSMutableDictionary dictionary];
        NSMutableDictionary *statuses=[NSMutableDictionary dictionary];
        const char *sql =
            "SELECT id,cwd,substr(coalesce(nullif(name,''),title),1,96),updated_at,project_id,rollout_path,"
            "EXISTS(SELECT 1 FROM thread_read_receipts r WHERE r.thread_id=threads.id AND r.first_unread_turn IS NOT NULL) "
            "FROM threads WHERE archived=0 AND thread_source='user' "
            "AND attached_thread_parent_id IS NULL "
            "ORDER BY coalesce(recency_at,updated_at) DESC";
        if (sqlite3_open_v2(dbPath.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL) == SQLITE_OK) {
            sqlite3_busy_timeout(db, 120);
            sqlite3_stmt *statement = NULL;
            if (sqlite3_prepare_v2(db, sql, -1, &statement, NULL) == SQLITE_OK) {
                double cutoff = (double)time(NULL) - 86400.0;
                while (sqlite3_step(statement) == SQLITE_ROW) {
                    const unsigned char *rawID = sqlite3_column_text(statement, 0);
                    if (!rawID) continue;
                    NSString *chatID = [NSString stringWithUTF8String:(const char *)rawID];
                    const unsigned char *rawCWD = sqlite3_column_text(statement, 1);
                    NSString *cwd = rawCWD ? [NSString stringWithUTF8String:(const char *)rawCWD] : @"";
                    const unsigned char *rawName = sqlite3_column_text(statement, 2);
                    NSString *name = rawName ? [NSString stringWithUTF8String:(const char *)rawName] : @"Untitled";
                    double updated = sqlite3_column_double(statement, 3);
                    const unsigned char *rawProject = sqlite3_column_text(statement, 4);
                    NSString *dbProject = rawProject ? [NSString stringWithUTF8String:(const char *)rawProject] : @"";
                    NSDictionary *assignment = [assignments[chatID] isKindOfClass:NSDictionary.class] ? assignments[chatID] : @{};
                    NSString *projectID = Text(assignment[@"projectId"], nil);
                    if (!projectID.length) projectID = dbProject;
                    if (!projectID.length) projectID = projectByRoot[cwd];
                    if (!projectID.length) projectID = cwd;

                    if (!namesByProject[projectID]) {
                        namesByProject[projectID] = cwd.lastPathComponent.length ? cwd.lastPathComponent : @"Other";
                        [projectIDs addObject:projectID];
                    }
                    BarTurn *turn=turns[chatID] ?: (turns[chatID]=[BarTurn new]);
                    statuses[chatID]=[turn read:(const char *)sqlite3_column_text(statement,5)
                                        unread:sqlite3_column_int(statement,6) || [unread containsObject:chatID]];
                    [chats addObject:@{
                        @"id": chatID,
                        @"name": name,
                        @"project": projectID,
                        @"active": @(updated >= cutoff)
                    }];
                }
                sqlite3_finalize(statement);
            }
            sqlite3_close(db);
        }

        NSMutableArray *projects = [NSMutableArray arrayWithCapacity:projectIDs.count];
        for (NSString *projectID in projectIDs) {
            id order = customOrders[projectID];
            [projects addObject:@{
                @"id": projectID,
                @"name": namesByProject[projectID] ?: @"Project",
                @"order": [order isKindOfClass:NSArray.class] ? order : @[]
            }];
        }

        return @{@"projects": projects, @"chats": chats, @"statuses": statuses};
    }
}
