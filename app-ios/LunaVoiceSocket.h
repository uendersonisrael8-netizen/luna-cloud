#import <Foundation/Foundation.h>

@class LunaVoiceSocket;

@protocol LunaVoiceSocketDelegate <NSObject>
- (void)voiceSocketDidOpen:(LunaVoiceSocket *)socket;
- (void)voiceSocket:(LunaVoiceSocket *)socket didReceiveMessageData:(NSData *)data;
- (void)voiceSocket:(LunaVoiceSocket *)socket didCloseWithError:(NSString *)errorMessage;
@end

// Cliente WebSocket minimo (RFC 6455) em Objective-C usando NSStream/CFStream.
// Compativel com iOS 5.1 (iPad 1): nao usa NSURLSessionWebSocketTask nem APIs iOS 13+.
// Suporta ws:// e wss://, mensagens de texto mascaradas, ping/pong e fragmentacao.
@interface LunaVoiceSocket : NSObject

@property (nonatomic, weak) id<LunaVoiceSocketDelegate> delegate;

- (id)initWithURLString:(NSString *)urlString;
- (void)connect;
- (void)close;
- (BOOL)isOpen;
- (void)sendJSONObject:(NSDictionary *)dictionary;

@end
