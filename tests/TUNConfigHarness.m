#import <Foundation/Foundation.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import "../proxy_conf_helper/TUNSupervisor.h"
// Pure configuration generation only: this program never calls SXTUNCommand.
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2) return 2;
        NSData *data = [NSData dataWithContentsOfFile:@(argv[1])];
        NSDictionary *request = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSDictionary *config = SXConfiguration(request, @"utun123");
        if (!config) return 1;
        NSData *json = [NSJSONSerialization dataWithJSONObject:config options:NSJSONWritingPrettyPrinted error:nil];
        fwrite(json.bytes, 1, json.length, stdout);
        return 0;
    }
}
