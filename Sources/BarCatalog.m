#import <Foundation/Foundation.h>
#include <sqlite3.h>
#include <time.h>
#include <float.h>

#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>

// Keep lifecycle state and pending question IDs. Never retain message text.
@interface BarTurn : NSObject {
    ino_t _inode;
    off_t _cursor;
    NSString *_state;
    NSMutableDictionary<NSString *, NSNumber *> *_questions;
    NSString *_lastCompletedTurn;
    NSTimeInterval _lastCompletedAt;
    NSTimeInterval _lastUserMessageAt;
}
- (NSString *)read:(const char *)path unreadTurn:(NSString *)unreadTurn publishedTurn:(NSString *)publishedTurn since:(NSTimeInterval *)since;
- (NSTimeInterval)lastUserMessageAt;
@end

@implementation BarTurn
- (NSTimeInterval)timestampFor:(NSDictionary *)event payload:(NSDictionary *)payload key:(NSString *)key {
    id value=payload[key] ?: event[@"timestamp"];
    if ([value isKindOfClass:NSNumber.class]) return [value doubleValue];
    if (![value isKindOfClass:NSString.class]) return 0;
    static NSISO8601DateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ formatter=[NSISO8601DateFormatter new]; formatter.formatOptions=NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds; });
    NSDate *date=[formatter dateFromString:value];
    if (!date) {
        static NSISO8601DateFormatter *plain;
        static dispatch_once_t plainOnce;
        dispatch_once(&plainOnce, ^{ plain=[NSISO8601DateFormatter new]; });
        date=[plain dateFromString:value];
    }
    return date.timeIntervalSince1970;
}
- (void)consumePayload:(NSDictionary *)payload event:(NSDictionary *)event {
    NSString *type=[payload[@"type"] isKindOfClass:NSString.class] ? payload[@"type"] : nil;
    if (!type) return;
    // A card belongs to its turn. Never resurrect an unanswered card from a closed turn.
    if ([type isEqual:@"task_started"] || [type isEqual:@"task_complete"] ||
        [type isEqual:@"turn_aborted"] || [type isEqual:@"error"]) [_questions removeAllObjects];
    if ([type isEqual:@"task_started"]) {
        _state=@"Working";
        return;
    }
    if ([type isEqual:@"task_complete"]) {
        _state=@"Done";
        _lastCompletedTurn=[payload[@"turn_id"] isKindOfClass:NSString.class] ? payload[@"turn_id"] : nil;
        _lastCompletedAt=[self timestampFor:event payload:payload key:@"completed_at"];
        return;
    }
    if ([type isEqual:@"turn_aborted"] || [type isEqual:@"error"]) {
        _state=@"Unknown";
        return;
    }
    if ([type isEqual:@"reasoning"] || [type isEqual:@"custom_tool_call"] || [type isEqual:@"function_call"]) {
        if (![_state isEqual:@"Done"]) _state=@"Working";
    }
    if ([type isEqual:@"function_call"] || [type isEqual:@"custom_tool_call"]) {
        NSString *name=[payload[@"name"] isKindOfClass:NSString.class] ? payload[@"name"] : @"";
        if (![name isEqual:@"request_user_input_async"] && ![name isEqual:@"request_user_input"]) return;
        NSString *call=[payload[@"call_id"] isKindOfClass:NSString.class] ? payload[@"call_id"] : payload[@"id"];
        if (![call isKindOfClass:NSString.class] || !call.length) return;
        NSTimeInterval started=[self timestampFor:event payload:payload key:@"started_at"];
        NSString *key=[name isEqual:@"request_user_input"] ? [@"sync:" stringByAppendingString:call] : call;
        _questions[key]=@(started);
        return;
    }
    if ([type isEqual:@"function_call_output"] || [type isEqual:@"custom_tool_call_output"]) {
        NSString *call=[payload[@"call_id"] isKindOfClass:NSString.class] ? payload[@"call_id"] : nil;
        if (call.length) {
            [_questions removeObjectForKey:[@"sync:" stringByAppendingString:call]];
            if (_questions[call]) {
                id result=payload[@"output"];
                if ([result isKindOfClass:NSString.class])
                    result=[NSJSONSerialization JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
                if (![result isKindOfClass:NSDictionary.class] || ![result[@"accepted"] isEqual:@YES])
                    [_questions removeObjectForKey:call];
            }
        }
        return;
    }
    // A new submitted prompt supersedes earlier async cards in a long running
    // turn. A structured reply only resolves the named card. Never age out
    // a card because the agent kept working or the user merely opened it.
    BOOL submitted=[event[@"type"] isEqual:@"event_msg"] && ([type isEqual:@"user_message"] ||
        ([type isEqual:@"item_completed"] && [payload[@"item"] isKindOfClass:NSDictionary.class] &&
         [payload[@"item"][@"type"] isEqual:@"UserMessage"]));
    if (submitted)
        _lastUserMessageAt=MAX(_lastUserMessageAt,[self timestampFor:event payload:payload key:@"timestamp"]);
    if (!_questions.count || (!submitted && !([type isEqual:@"message"] && [payload[@"role"] isEqual:@"user"]))) return;
    id content=[type isEqual:@"item_completed"] ? payload[@"item"][@"content"] :
               [type isEqual:@"user_message"] ? payload[@"message"] : payload[@"content"];
    if (!content) return;
    NSArray *parts=[content isKindOfClass:NSArray.class] ? content : @[content];
    for (id part in parts) {
        id text=[part isKindOfClass:NSDictionary.class] ? part[@"text"] : part;
        if (![text isKindOfClass:NSString.class]) continue;
        NSString *open=@"<send_user_message_question_reply>";
        NSRange start=[text rangeOfString:open];
        if (start.location==NSNotFound) continue;
        NSString *body=[text substringFromIndex:NSMaxRange(start)];
        NSRange end=[body rangeOfString:@"</send_user_message_question_reply>"];
        if (end.location==NSNotFound) return;
        NSData *data=[[body substringToIndex:end.location] dataUsingEncoding:NSUTF8StringEncoding];
        id replies=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([replies isKindOfClass:NSDictionary.class]) replies=@[replies];
        if (![replies isKindOfClass:NSArray.class]) return;
        for (id reply in replies) {
            id key=[reply isKindOfClass:NSDictionary.class] ? reply[@"questionItemId"] : nil;
            if (![key isKindOfClass:NSString.class]) continue;
            id ids=[NSJSONSerialization JSONObjectWithData:[key dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
            if ([ids isKindOfClass:NSArray.class] && [ids count]>=2 && [ids[0] isEqual:@"request_user_input_async"])
                [_questions removeObjectForKey:ids[1]];
        }
        return;
    }
    if (submitted) for (NSString *key in _questions.allKeys)
        if (![key hasPrefix:@"sync:"]) [_questions removeObjectForKey:key];
}
- (NSString *)read:(const char *)path unreadTurn:(NSString *)unreadTurn publishedTurn:(NSString *)publishedTurn since:(NSTimeInterval *)since {
    if (since) *since=0;
    struct stat st;
    if (!path || stat(path,&st) || !S_ISREG(st.st_mode)) return @"Unknown";
    if (_inode!=st.st_ino || _cursor>st.st_size) {
        _state=nil; _cursor=0; _inode=st.st_ino; _questions=[NSMutableDictionary dictionary];
        _lastCompletedTurn=nil; _lastCompletedAt=0; _lastUserMessageAt=0;
    }
    if (st.st_size>_cursor) {
        int fd=open(path,O_RDONLY|O_CLOEXEC);
        if (fd<0) return @"Unknown";
        off_t start=_cursor ?: MAX(0,st.st_size-4*1024*1024);
        size_t count=(size_t)(st.st_size-start);
        NSMutableData *data=[NSMutableData dataWithLength:count];
        if (pread(fd,data.mutableBytes,count,start)!=(ssize_t)count) { close(fd); return @"Unknown"; }
        close(fd);
        const char *base=data.bytes,*end=base+data.length,*line=base;
        while (line<end) {
            const char *nl=memchr(line,'\n',end-line);
            if (!nl) break;
            size_t lineLength=(size_t)(nl-line);
            size_t prefixLength=MIN(lineLength,(size_t)384);
#define HAS(tag) memmem(line,prefixLength,tag,sizeof(tag)-1)
            BOOL candidate=HAS("\"task_started\"") || HAS("\"task_complete\"") ||
                HAS("\"turn_aborted\"") || HAS("\"error\"") || HAS("\"function_call\"") ||
                (HAS("\"custom_tool_call\"") && memmem(line,lineLength,"request_user_input",18)) ||
                HAS("\"UserMessage\"") || HAS("\"user_message\"") ||
                (!_state && (HAS("\"reasoning\"") || HAS("\"custom_tool_call\"") || HAS("\"function_call\""))) ||
                (_questions.count && (HAS("\"function_call_output\"") || HAS("\"custom_tool_call_output\"") || HAS("\"message\"")));
#undef HAS
            if ((line!=base || start==_cursor) && candidate) {
                NSDictionary *root=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:lineLength] options:NSJSONReadingFragmentsAllowed error:nil];
                NSDictionary *payload=[root isKindOfClass:NSDictionary.class] && [root[@"payload"] isKindOfClass:NSDictionary.class] ? root[@"payload"] : nil;
                if (payload) [self consumePayload:payload event:root];
            }
            line=nl+1;
        }
        _cursor=start+(line-base);
    }
    NSTimeInterval cutoff=[NSDate date].timeIntervalSince1970-86400.0;
    if (_questions.count) {
        NSTimeInterval earliest=DBL_MAX;
        for (NSNumber *value in _questions.allValues) if (value.doubleValue>cutoff) earliest=MIN(earliest,value.doubleValue);
        if (earliest<DBL_MAX) {
            if (since) *since=earliest;
            return @"Question";
        }
    }
    if ([_state isEqual:@"Working"]) return @"Working";
    if ([_state isEqual:@"Done"] && unreadTurn.length && publishedTurn.length && [_lastCompletedTurn isEqual:publishedTurn] && _lastCompletedAt>cutoff) {
        if (since) *since=_lastCompletedAt;
        return @"Done";
    }
    return @"Unknown";
}
- (NSTimeInterval)lastUserMessageAt { return _lastUserMessageAt; }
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
        NSMutableDictionary *since=[NSMutableDictionary dictionary];
        BOOL idle=NO, keyboardIdle=NO;
        const char *sql =
            "SELECT id,cwd,substr(coalesce(nullif(name,''),title),1,96),updated_at,project_id,rollout_path,"
            "r.first_unread_turn,r.last_published_turn,archived,attached_thread_parent_id FROM threads LEFT JOIN thread_read_receipts r ON r.thread_id=threads.id "
            "WHERE thread_source='user' AND (archived=0 OR updated_at>unixepoch()-480) "
            "ORDER BY coalesce(recency_at,updated_at) DESC";
        if (sqlite3_open_v2(dbPath.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL) == SQLITE_OK) {
            sqlite3_busy_timeout(db, 120);
            sqlite3_stmt *statement = NULL;
            if (sqlite3_prepare_v2(db, sql, -1, &statement, NULL) == SQLITE_OK) {
                double now=NSDate.date.timeIntervalSince1970, cutoff=now-86400;
                idle=keyboardIdle=YES;
                int result;
                while ((result=sqlite3_step(statement)) == SQLITE_ROW) {
                    const unsigned char *rawID = sqlite3_column_text(statement, 0);
                    if (!rawID) continue;
                    NSString *chatID = [NSString stringWithUTF8String:(const char *)rawID];
                    double updated=sqlite3_column_double(statement,3);
                    BOOL archived=sqlite3_column_int(statement,8)!=0;
                    BOOL side=sqlite3_column_type(statement,9)!=SQLITE_NULL;
                    NSString *state=@"Unknown";
                    NSTimeInterval started=0;
                    if (updated>cutoff) {
                        BarTurn *turn=turns[chatID] ?: (turns[chatID]=[BarTurn new]);
                        const unsigned char *first=sqlite3_column_text(statement,6), *last=sqlite3_column_text(statement,7);
                        state=[turn read:(const char *)sqlite3_column_text(statement,5)
                              unreadTurn:first ? @((const char *)first) : nil
                           publishedTurn:last ? @((const char *)last) : nil since:&started];
                        if (turn.lastUserMessageAt>now-240) keyboardIdle=NO;
                        if (turn.lastUserMessageAt>now-480) idle=NO;
                        if (!archived &&
                            ([state isEqual:@"Working"] || [state isEqual:@"Question"])) idle=keyboardIdle=NO;
                    }
                    // Count messages in side chats without adding them to the main scrubber.
                    if (archived || side) continue;
                    statuses[chatID]=state;
                    if (started>0) since[chatID]=@(started);
                    const unsigned char *rawCWD = sqlite3_column_text(statement, 1);
                    NSString *cwd = rawCWD ? [NSString stringWithUTF8String:(const char *)rawCWD] : @"";
                    const unsigned char *rawName = sqlite3_column_text(statement, 2);
                    NSString *name = rawName ? [NSString stringWithUTF8String:(const char *)rawName] : @"Untitled";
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
                    [chats addObject:@{
                        @"id": chatID,
                        @"name": name,
                        @"project": projectID,
                        @"active": @(updated > cutoff)
                    }];
                }
                if (result!=SQLITE_DONE) idle=keyboardIdle=NO;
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

        return @{@"projects": projects, @"chats": chats, @"statuses": statuses, @"since": since, @"idle": @(idle), @"keyboardIdle": @(keyboardIdle)};
    }
}
