// Privileged TUN supervisor. It builds a restricted configuration itself;
// user-writable files are never passed to sing-box as root configuration.
#import <sys/stat.h>
#import <sys/file.h>
#import <sys/wait.h>
#import <sys/socket.h>
#import <net/if.h>
#import <arpa/inet.h>
#import <libproc.h>
#import <signal.h>
#import <fcntl.h>
#import <unistd.h>
#import <pwd.h>

static NSString *const SXTUNRoot = @"/Library/Application Support/ShadowsocksX-NG/tun-state";
static NSString *const SXTUNCore = @"/Library/Application Support/ShadowsocksX-NG/sing-box";
static volatile sig_atomic_t SXTUNStopping = 0;
static void SXTUNSignal(int signalNumber) { SXTUNStopping = 1; }
static NSString *SXTUNPath(NSString *name) { return [SXTUNRoot stringByAppendingPathComponent:name]; }
static BOOL SXRootFile(NSString *path) {
    struct stat s;
    return lstat(path.fileSystemRepresentation, &s) == 0 && S_ISREG(s.st_mode) && s.st_uid == 0 && !(s.st_mode & 0022);
}
static NSDictionary *SXReadState(void) {
    if (!SXRootFile(SXTUNPath(@"session.json"))) return nil;
    NSData *data = [NSData dataWithContentsOfFile:SXTUNPath(@"session.json")];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
}
static BOOL SXWriteState(NSDictionary *state) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:state options:0 error:nil];
    BOOL ok = data && [data writeToFile:SXTUNPath(@"session.json") options:NSDataWritingAtomic error:nil];
    chmod(SXTUNPath(@"session.json").fileSystemRepresentation, 0600); return ok;
}
static BOOL SXProcess(pid_t pid, uid_t uid, NSString *path, NSNumber *started) {
    struct proc_bsdinfo info = {0};
    if (pid <= 1 || proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info) || info.pbi_uid != uid) return NO;
    if (started && info.pbi_start_tvsec != started.unsignedLongLongValue) return NO;
    if (path) {
        char executable[PROC_PIDPATHINFO_MAXSIZE] = {0};
        if (proc_pidpath(pid, executable, sizeof(executable)) <= 0 || ![path isEqualToString:@(executable)]) return NO;
    }
    return YES;
}
static NSNumber *SXStarted(pid_t pid) {
    struct proc_bsdinfo info = {0};
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info)) return nil;
    return @(info.pbi_start_tvsec);
}
static NSDictionary *SXDNSSnapshot(void) {
    SCPreferencesRef prefs = SCPreferencesCreate(NULL, CFSTR("ShadowsocksX-NG TUN"), NULL);
    if (!prefs) return nil;
    NSDictionary *services = (__bridge NSDictionary *)SCPreferencesGetValue(prefs, kSCPrefNetworkServices);
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
    for (NSString *key in services) {
        NSString *hardware = [services[key] valueForKeyPath:@"Interface.Hardware"];
        if (![@[@"AirPort", @"Wi-Fi", @"Ethernet"] containsObject:hardware]) continue;
        NSString *path = [NSString stringWithFormat:@"/NetworkServices/%@/DNS", key];
        NSDictionary *old = (__bridge NSDictionary *)SCPreferencesPathGetValue(prefs, (__bridge CFStringRef)path);
        snapshot[key] = old ?: @{};
    }
    CFRelease(prefs); return snapshot;
}
static BOOL SXDNS(NSDictionary *snapshot, BOOL restore) {
    SCPreferencesRef prefs = SCPreferencesCreate(NULL, CFSTR("ShadowsocksX-NG TUN"), NULL);
    if (!prefs || !SCPreferencesLock(prefs, TRUE)) { if (prefs) CFRelease(prefs); return NO; }
    BOOL ok = YES;
    for (NSString *key in snapshot) {
        NSString *path = [NSString stringWithFormat:@"/NetworkServices/%@/DNS", key];
        NSDictionary *current = (__bridge NSDictionary *)SCPreferencesPathGetValue(prefs, (__bridge CFStringRef)path);
        NSMutableDictionary *dns = current ? [current mutableCopy] : [NSMutableDictionary dictionary];
        if (restore) {
            // Preserve manual DNS changes made after TUN was enabled.
            if (![dns[@"ServerAddresses"] isEqual:@[@"198.18.0.2"]]) continue;
            id old = snapshot[key][@"ServerAddresses"];
            if (old) dns[@"ServerAddresses"] = old; else [dns removeObjectForKey:@"ServerAddresses"];
        } else { dns[@"ServerAddresses"] = @[@"198.18.0.2"]; }
        if (dns.count) ok = SCPreferencesPathSetValue(prefs, (__bridge CFStringRef)path, (__bridge CFDictionaryRef)dns) && ok;
        else if (current) ok = SCPreferencesPathRemoveValue(prefs, (__bridge CFStringRef)path) && ok;
    }
    ok = SCPreferencesCommitChanges(prefs) && ok;
    ok = SCPreferencesApplyChanges(prefs) && ok;
    SCPreferencesUnlock(prefs); CFRelease(prefs); return ok;
}
static void SXKillCore(pid_t pid, NSNumber *started) {
    if (!SXProcess(pid, 0, SXTUNCore, started)) return;
    kill(pid, SIGTERM);
    for (int i = 0; i < 40; i++) {
        int status; if (waitpid(pid, &status, WNOHANG) == pid || !SXProcess(pid, 0, SXTUNCore, started)) return;
        usleep(100000);
    }
    if (SXProcess(pid, 0, SXTUNCore, started)) { kill(pid, SIGKILL); waitpid(pid, NULL, 0); }
}
static NSArray *SXStrings(id object, BOOL domains) {
    if (![object isKindOfClass:NSArray.class] || [object count] > 200000) return nil;
    NSMutableArray *result = [NSMutableArray array];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"];
    for (id value in object) {
        if (![value isKindOfClass:NSString.class] || [value length] == 0 || [value length] > 253) return nil;
        if (domains) {
            if ([value rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound) return nil;
        } else {
            NSArray *pair = [value componentsSeparatedByString:@"/"];
            if (pair.count != 2) return nil;
            int prefix = [pair[1] intValue]; struct in6_addr a6; struct in_addr a4;
            if (prefix <= 0 || !((inet_pton(AF_INET, [pair[0] UTF8String], &a4) == 1 && prefix <= 32) ||
                                (inet_pton(AF_INET6, [pair[0] UTF8String], &a6) == 1 && prefix <= 128))) return nil;
        }
        [result addObject:value];
    }
    return result;
}
static NSArray *SXCustomRules(id object) {
    if (![object isKindOfClass:NSArray.class] || [object count] > 10000) return nil;
    NSMutableArray *result = [NSMutableArray array];
    NSSet *fields = [NSSet setWithArray:@[@"domain", @"domain_suffix", @"domain_keyword", @"domain_regex", @"ip_cidr"]];
    for (id item in object) {
        if (![item isKindOfClass:NSDictionary.class] || [item count] != 2) return nil;
        NSString *outbound = item[@"outbound"];
        if (![@[@"direct", @"proxy"] containsObject:outbound]) return nil;
        NSMutableDictionary *safe = [@{@"action": @"route", @"outbound": outbound} mutableCopy];
        for (NSString *key in item) {
            if ([key isEqualToString:@"outbound"]) continue;
            if (![fields containsObject:key] || ![item[key] isKindOfClass:NSArray.class] || [item[key] count] != 1) return nil;
            NSString *value = [item[key] firstObject];
            if (![value isKindOfClass:NSString.class] || value.length == 0 || value.length > 2048 || [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
            safe[key] = @[value];
        }
        [result addObject:safe];
    }
    return result;
}
// Return NODATA, not NXDOMAIN. HTTPS and SVCB can advertise IPv6 via ipv6hint
// even to clients that did not ask for AAAA. Keep A on the original resolver.
static void SXIPv4DNS(NSMutableArray *rules, NSDictionary *match) {
    NSMutableDictionary *empty = [match mutableCopy];
    empty[@"query_type"] = @[@"AAAA", @"HTTPS", @"SVCB"];
    empty[@"action"] = @"predefined";
    empty[@"rcode"] = @"NOERROR";
    [rules addObject:empty];
}

// Keep the original first-match order, including direct IPv6 exceptions.
static void SXIPv4Proxy(NSMutableArray *rules, NSDictionary *match) {
    NSMutableDictionary *reject = [match mutableCopy];
    [reject removeObjectForKey:@"outbound"];
    reject[@"ip_version"] = @6;
    reject[@"action"] = @"reject";
    reject[@"no_drop"] = @YES;
    [rules addObject:reject];
    if (match.count) [rules addObject:match]; // The final proxy is implicit.
}

static NSDictionary *SXConfiguration(NSDictionary *request, NSString *interface) {
    NSString *mode = request[@"mode"];
    if (![@[@"mainland", @"global"] containsObject:mode]) return nil;
    NSString *socks = request[@"socksAddress"];
    // The backend remains a local unprivileged SOCKS server.
    if (![@[@"127.0.0.1", @"::1", @"localhost", @"0.0.0.0", @"::"] containsObject:socks]) return nil;
    int port = [request[@"socksPort"] intValue]; if (port < 1 || port > 65535) return nil;
    NSArray *domains = SXStrings(request[@"domains"], YES), *cidrs = SXStrings(request[@"cidrs"], NO);
    NSArray *bootstrap = SXStrings(request[@"bootstrapDomains"], YES), *custom = SXCustomRules(request[@"customRules"]);
    if (!domains || !cidrs || !bootstrap || !custom || ([mode isEqualToString:@"mainland"] && (domains.count < 100 || cidrs.count < 100))) return nil;
    NSMutableArray *dnsRules = [NSMutableArray array];
    if (bootstrap.count) {
        SXIPv4DNS(dnsRules, @{@"domain": bootstrap});
        [dnsRules addObject:@{@"domain": bootstrap, @"action": @"route", @"server": @"dns-direct"}];
    }
    // Direct-only custom domains are resolved domestically; forced proxy domains remotely.
    for (NSDictionary *rule in custom) {
        if (rule[@"ip_cidr"]) continue;
        NSMutableDictionary *dns = [rule mutableCopy]; [dns removeObjectForKey:@"outbound"];
        if ([rule[@"outbound"] isEqual:@"proxy"]) SXIPv4DNS(dnsRules, dns);
        dns[@"server"] = [rule[@"outbound"] isEqual:@"direct"] ? @"dns-direct" : @"dns-proxy";
        [dnsRules addObject:dns];
    }
    if ([mode isEqual:@"mainland"]) [dnsRules addObject:@{@"domain_suffix": domains, @"action": @"route", @"server": @"dns-direct"}];
    SXIPv4DNS(dnsRules, @{});
    struct passwd *user = getpwuid(getuid());
    if (!user) return nil;
    NSString *base = [@(user->pw_dir) stringByAppendingPathComponent:@"Library/Application Support/ShadowsocksX-NG"];
    NSMutableArray *backendPaths = [NSMutableArray array];
    for (NSString *relative in @[@"ss-local/ss-local", @"simple-obfs/obfs-local", @"v2ray-plugin/v2ray-plugin", @"kcptun/client"])
        [backendPaths addObject:[base stringByAppendingPathComponent:relative]];
    NSMutableArray *rules = [NSMutableArray arrayWithArray:@[
        @{@"action": @"sniff"},
        @{@"port": @[@53], @"action": @"hijack-dns"},
        @{@"process_path": backendPaths, @"action": @"route", @"outbound": @"direct"},
        @{@"ip_is_private": @YES, @"action": @"route", @"outbound": @"direct"},
        @{@"domain": @[@"localhost"], @"domain_suffix": @[@"local"], @"action": @"route", @"outbound": @"direct"}
    ]];
    for (NSDictionary *rule in custom) {
        if ([rule[@"outbound"] isEqual:@"proxy"]) SXIPv4Proxy(rules, rule);
        else [rules addObject:rule];
    }
    if ([mode isEqual:@"mainland"]) {
        [rules addObject:@{@"domain_suffix": domains, @"action": @"route", @"outbound": @"direct"}];
        SXIPv4Proxy(rules, @{@"domain_regex": @[@".+"], @"action": @"route", @"outbound": @"proxy"});
        [rules addObject:@{@"ip_cidr": cidrs, @"action": @"route", @"outbound": @"direct"}];
    }
    SXIPv4Proxy(rules, @{});
    NSString *local = [socks isEqual:@"::"] ? @"::1" : ([@[@"0.0.0.0", @"localhost"] containsObject:socks] ? @"127.0.0.1" : socks);
    return @{
        @"log": @{@"level": @"warn", @"timestamp": @YES},
        @"dns": @{@"servers": @[
            // New DNS transports dial directly when detour is omitted.
            @{@"type": @"udp", @"tag": @"dns-direct", @"server": @"223.5.5.5", @"server_port": @53},
            @{@"type": @"https", @"tag": @"dns-proxy", @"server": @"1.1.1.1", @"server_port": @443, @"path": @"/dns-query", @"detour": @"proxy", @"tls": @{@"enabled": @YES, @"server_name": @"cloudflare-dns.com"}}
        ], @"rules": dnsRules, @"final": @"dns-proxy", @"reverse_mapping": @YES},
        @"inbounds": @[@{@"type": @"tun", @"tag": @"tun-in", @"interface_name": interface,
                         @"address": @[@"198.18.0.1/30", @"fdfe:dcba:9876::1/126"], @"mtu": @1500,
                         @"auto_route": @YES, @"dns_mode": @"disabled", @"stack": @"mixed"}],
        @"outbounds": @[@{@"type": @"direct", @"tag": @"direct"},
                        @{@"type": @"socks", @"tag": @"proxy", @"server": local, @"server_port": @(port), @"version": @"5"}],
        @"route": @{@"auto_detect_interface": @YES, @"default_domain_resolver": @"dns-direct", @"rules": rules, @"final": @"proxy"}
    };
}
static BOOL SXSupervisorAlive(NSDictionary *state) {
    char executable[PROC_PIDPATHINFO_MAXSIZE] = {0}; proc_pidpath(getpid(), executable, sizeof(executable));
    return state && SXProcess([state[@"pid"] intValue], 0, @(executable), state[@"started"]);
}
static BOOL SXSOCKSReady(NSString *host, int port) {
    struct sockaddr_storage address = {0}; socklen_t length;
    if ([host isEqual:@"::1"]) {
        struct sockaddr_in6 *a = (struct sockaddr_in6 *)&address; a->sin6_len = sizeof(*a); a->sin6_family = AF_INET6;
        a->sin6_port = htons(port); inet_pton(AF_INET6, "::1", &a->sin6_addr); length = sizeof(*a);
    } else {
        struct sockaddr_in *a = (struct sockaddr_in *)&address; a->sin_len = sizeof(*a); a->sin_family = AF_INET;
        a->sin_port = htons(port); inet_pton(AF_INET, "127.0.0.1", &a->sin_addr); length = sizeof(*a);
    }
    for (int attempt = 0; attempt < 30 && !SXTUNStopping; attempt++) {
        int fd = socket(address.ss_family, SOCK_STREAM, 0);
        if (fd < 0) return NO;
        struct timeval timeout = {1, 0}; setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)); setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
        unsigned char hello[] = {5, 1, 0}, reply[2] = {0};
        int flags = fcntl(fd, F_GETFL); fcntl(fd, F_SETFL, flags | O_NONBLOCK);
        int connected = connect(fd, (struct sockaddr *)&address, length);
        if (connected != 0 && errno == EINPROGRESS) {
            fd_set writable; FD_ZERO(&writable); FD_SET(fd, &writable); struct timeval wait = {1, 0};
            int error = 1; socklen_t size = sizeof(error);
            if (select(fd + 1, NULL, &writable, NULL, &wait) > 0) getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size);
            connected = error == 0 ? 0 : -1;
        }
        fcntl(fd, F_SETFL, flags);
        BOOL ok = connected == 0 && send(fd, hello, sizeof(hello), 0) == sizeof(hello) && recv(fd, reply, sizeof(reply), MSG_WAITALL) == sizeof(reply) && reply[0] == 5 && reply[1] == 0;
        close(fd); if (ok) return YES; usleep(100000);
    }
    return NO;
}
static int SXRunTUNWorker(int readyFD, int lockFD) {
    NSDictionary *launch = nil;
    if (SXRootFile(SXTUNPath(@"launch.json"))) {
        launch = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:SXTUNPath(@"launch.json")] options:0 error:nil];
    }
    if (!launch) return 1;
    uid_t caller = [launch[@"uid"] unsignedIntValue]; pid_t appPID = [launch[@"appPID"] intValue];
    NSNumber *appStarted = launch[@"appStarted"]; NSString *interface = launch[@"interface"];
    NSDictionary *dns = launch[@"dns"];
    umask(0077);
    signal(SIGTERM, SXTUNSignal); signal(SIGINT, SXTUNSignal); signal(SIGHUP, SXTUNSignal); signal(SIGPIPE, SIG_IGN);
    int logFD = open(SXTUNPath(@"core.log").fileSystemRepresentation, O_CREAT | O_WRONLY | O_TRUNC | O_NOFOLLOW, 0600);
    int nullFD = open("/dev/null", O_RDWR); dup2(nullFD, STDIN_FILENO);
    dup2(logFD >= 0 ? logFD : nullFD, STDOUT_FILENO); dup2(logFD >= 0 ? logFD : nullFD, STDERR_FILENO);
    if (logFD >= 0) close(logFD); close(nullFD);
    if (!SXSOCKSReady(launch[@"socksAddress"], [launch[@"socksPort"] intValue])) {
        fprintf(stderr, "本地 SOCKS5 服务未就绪，未修改 DNS 或路由。\n");
        char failure = '0'; write(readyFD, &failure, 1); close(readyFD); close(lockFD); return 1;
    }
    const char *configPath = SXTUNPath(@"config.json").fileSystemRepresentation;
    const char *corePath = SXTUNCore.fileSystemRepresentation;
    pid_t child = fork();
    if (child == 0) {
        close(readyFD); close(lockFD);
        char *const environment[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=/var/root", NULL};
        char *const arguments[] = {(char *)corePath, "run", "-c", (char *)configPath, NULL};
        execve(corePath, arguments, environment); _exit(127);
    }
    NSNumber *coreStarted = nil;
    for (int i = 0; child > 0 && i < 20 && !coreStarted; i++) { coreStarted = SXStarted(child); if (!coreStarted) usleep(10000); }
    NSMutableDictionary *session = [@{@"uid": @(caller), @"pid": @(getpid()), @"started": SXStarted(getpid()) ?: @0,
        @"appPID": @(appPID), @"appStarted": appStarted, @"corePID": @(child), @"coreStarted": coreStarted ?: @0,
        @"dns": dns, @"ready": @NO} mutableCopy];
    BOOL started = child > 0 && SXWriteState(session);
    for (int i = 0; started && i < 80; i++) {
        int status; if (waitpid(child, &status, WNOHANG) == child || SXTUNStopping) { started = NO; break; }
        if (if_nametoindex(interface.UTF8String)) break;
        usleep(100000);
    }
    started = started && if_nametoindex(interface.UTF8String) && SXDNS(dns, NO);
    if (started) { session[@"ready"] = @YES; started = SXWriteState(session); }
    char answer = started ? '1' : '0'; write(readyFD, &answer, 1); close(readyFD);
    while (started && !SXTUNStopping && SXProcess(appPID, caller, nil, appStarted)) {
        int status; if (waitpid(child, &status, WNOHANG) == child) break;
        sleep(1);
    }
    SXKillCore(child, session[@"coreStarted"]);
    BOOL restored = SXDNS(dns, YES);
    if (restored) unlink(SXTUNPath(@"session.json").fileSystemRepresentation);
    close(lockFD); _exit(restored ? 0 : 1);
}

static int SXTUNCommand(int argc, const char *argv[]) {
    if (argc == 4 && strcmp(argv[1], "--tun-worker") == 0) {
        if (getuid() != 0 || geteuid() != 0) return 1;
        return SXRunTUNWorker(atoi(argv[2]), atoi(argv[3]));
    }
    if (argc == 2 && strcmp(argv[1], "--tun-recover") == 0 && getuid() == 0 && geteuid() == 0) {
        NSDictionary *stale = SXReadState();
        if (!stale || SXSupervisorAlive(stale)) return 0;
        SXKillCore([stale[@"corePID"] intValue], stale[@"coreStarted"]);
        if (!SXDNS(stale[@"dns"] ?: @{}, YES)) return 1;
        unlink(SXTUNPath(@"session.json").fileSystemRepresentation); return 0;
    }
    uid_t caller = getuid();
    if (caller == 0 || geteuid() != 0) { fprintf(stderr, "TUN requires the installed administrator helper.\n"); return 1; }
    uid_t consoleUID = (uid_t)-1; gid_t consoleGID = (gid_t)-1;
    CFStringRef console = SCDynamicStoreCopyConsoleUser(NULL, &consoleUID, &consoleGID);
    if (console) CFRelease(console);
    if (consoleUID != caller) { fprintf(stderr, "TUN is available to the logged-in desktop user only.\n"); return 1; }
    struct stat directory;
    if (lstat(SXTUNRoot.fileSystemRepresentation, &directory) == 0) {
        if (!S_ISDIR(directory.st_mode) || directory.st_uid != 0 || (directory.st_mode & 0022)) return 1;
    } else if (mkdir(SXTUNRoot.fileSystemRepresentation, 0755) != 0) return 1;
    NSString *command = @(argv[1]);
    NSDictionary *state = SXReadState();
    if ([command isEqual:@"--tun-status"]) {
        BOOL active = [state[@"uid"] unsignedIntValue] == caller && [state[@"ready"] boolValue] && SXSupervisorAlive(state);
        printf("%s", active ? "running" : "stopped"); return 0;
    }
    if (state && [state[@"uid"] unsignedIntValue] != caller && SXSupervisorAlive(state)) { fprintf(stderr, "Another user owns the active TUN session.\n"); return 1; }
    if (SXSupervisorAlive(state)) {
        kill([state[@"pid"] intValue], SIGTERM);
        for (int i = 0; i < 80 && SXSupervisorAlive(state); i++) usleep(100000);
        if (SXSupervisorAlive(state)) { fprintf(stderr, "Previous TUN session did not stop; no new session was started.\n"); return 1; }
    }
    // Recover only our own persisted session, never arbitrary routes/DNS.
    state = SXReadState();
    if (state) {
        SXKillCore([state[@"corePID"] intValue], state[@"coreStarted"]);
        if (!SXDNS(state[@"dns"] ?: @{}, YES)) { fprintf(stderr, "Cannot restore previous TUN DNS settings.\n"); return 1; }
        unlink(SXTUNPath(@"session.json").fileSystemRepresentation);
    }
    if ([command isEqual:@"--tun-stop"]) return 0;
    if (![command isEqual:@"--tun-start"] || argc != 4 || !SXRootFile(SXTUNCore)) return 1;
    pid_t appPID = atoi(argv[2]); NSNumber *appStarted = SXStarted(appPID);
    if (!appStarted || !SXProcess(appPID, caller, nil, appStarted)) return 1;
    int requestFD = open(argv[3], O_RDONLY | O_NOFOLLOW); struct stat file;
    if (requestFD < 0 || fstat(requestFD, &file) || !S_ISREG(file.st_mode) || file.st_uid != caller || file.st_size <= 0 || file.st_size > 15000000) { if (requestFD >= 0) close(requestFD); return 1; }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)file.st_size];
    size_t readCount = 0; while (readCount < data.length) { ssize_t n = read(requestFD, (char *)data.mutableBytes + readCount, data.length - readCount); if (n <= 0) break; readCount += n; } close(requestFD);
    if (readCount != data.length) return 1;
    NSDictionary *request = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![request isKindOfClass:NSDictionary.class]) return 1;
    NSString *interface = nil;
    for (int index = 123; index < 1000; index++) { NSString *name = [NSString stringWithFormat:@"utun%d", index]; if (!if_nametoindex(name.UTF8String)) { interface = name; break; } }
    if (!interface) return 1;
    NSDictionary *config = SXConfiguration(request, interface), *dns = SXDNSSnapshot();
    if (!config || !dns || dns.count == 0) { fprintf(stderr, "Invalid TUN configuration or no supported network service.\n"); return 1; }
    int lockFD = open(SXTUNPath(@"lock").fileSystemRepresentation, O_CREAT | O_RDWR | O_NOFOLLOW, 0600);
    if (lockFD < 0 || flock(lockFD, LOCK_EX | LOCK_NB) != 0) { if (lockFD >= 0) close(lockFD); return 1; }
    NSData *configData = [NSJSONSerialization dataWithJSONObject:config options:0 error:nil];
    if (![configData writeToFile:SXTUNPath(@"config.json") options:NSDataWritingAtomic error:nil]) { close(lockFD); return 1; }
    chmod(SXTUNPath(@"config.json").fileSystemRepresentation, 0600);
    int ready[2]; if (pipe(ready)) { close(lockFD); return 1; }
    NSDictionary *launch = @{@"uid": @(caller), @"appPID": @(appPID), @"appStarted": appStarted, @"interface": interface, @"dns": dns, @"socksAddress": config[@"outbounds"][1][@"server"], @"socksPort": config[@"outbounds"][1][@"server_port"]};
    NSData *launchData = [NSJSONSerialization dataWithJSONObject:launch options:0 error:nil];
    if (![launchData writeToFile:SXTUNPath(@"launch.json") options:NSDataWritingAtomic error:nil]) { close(lockFD); close(ready[0]); close(ready[1]); return 1; }
    chmod(SXTUNPath(@"launch.json").fileSystemRepresentation, 0600);
    char readyArgument[24], lockArgument[24]; snprintf(readyArgument, sizeof(readyArgument), "%d", ready[1]); snprintf(lockArgument, sizeof(lockArgument), "%d", lockFD);
    const char *helperPath = "/Library/Application Support/ShadowsocksX-NG/proxy_conf_helper";
    char *const workerArguments[] = {(char *)helperPath, "--tun-worker", readyArgument, lockArgument, NULL};
    char *const workerEnvironment[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=/var/root", NULL};
    pid_t supervisor = fork();
    if (supervisor < 0) { close(lockFD); close(ready[0]); close(ready[1]); return 1; }
    if (supervisor > 0) {
        close(lockFD); close(ready[1]); char result = 0;
        fd_set set; FD_ZERO(&set); FD_SET(ready[0], &set); struct timeval timeout = {15, 0};
        int status = select(ready[0] + 1, &set, NULL, NULL, &timeout);
        if (status > 0) read(ready[0], &result, 1); close(ready[0]);
        if (result != '1') {
            kill(supervisor, SIGTERM);
            fprintf(stderr, "TUN 未能启动，辅助程序正在恢复 DNS 并释放虚拟网卡。\n");
            if (SXRootFile(SXTUNPath(@"core.log"))) {
                NSData *log = [NSData dataWithContentsOfFile:SXTUNPath(@"core.log")];
                NSUInteger start = log.length > 2000 ? log.length - 2000 : 0;
                NSString *message = [[NSString alloc] initWithData:[log subdataWithRange:NSMakeRange(start, log.length - start)] encoding:NSUTF8StringEncoding];
                if (message) fprintf(stderr, "%s\n", message.UTF8String);
            }
            return 1;
        }
        return 0;
    }
    // Use only async-signal-safe libc calls between fork and exec. Foundation
    // and SystemConfiguration may already have background threads on macOS.
    close(ready[0]); setsid(); setgid(0); setuid(0);
    execve(helperPath, workerArguments, workerEnvironment); _exit(127);
}
