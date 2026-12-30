#import "LunaAppDelegate.h"
#import "LunaChatViewController.h"

@implementation LunaAppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    self.window.backgroundColor = [UIColor colorWithRed:33.0f / 255.0f green:33.0f / 255.0f blue:33.0f / 255.0f alpha:1.0f];

    // No iOS 7+ a barra de status fica sobre o conteúdo; pedimos texto claro.
    if ([[[UIDevice currentDevice] systemVersion] floatValue] >= 7.0f) {
        [[UIApplication sharedApplication] setStatusBarStyle:UIStatusBarStyleLightContent animated:NO];
    }

    LunaChatViewController *controller = [[LunaChatViewController alloc] init];
    self.rootViewController = controller;
    self.window.rootViewController = controller;
    [self.window makeKeyAndVisible];
    return YES;
}

- (void)applicationDidReceiveMemoryWarning:(UIApplication *)application {
    // A interface é propositalmente leve para o iPad 1 (256 MB de RAM).
}

@end
