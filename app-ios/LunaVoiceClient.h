#import <Foundation/Foundation.h>

@class LunaVoiceClient;

@protocol LunaVoiceClientDelegate <NSObject>
- (void)voiceClientDidBecomeReady:(LunaVoiceClient *)client;
- (void)voiceClient:(LunaVoiceClient *)client didReceiveInputTranscript:(NSString *)text;
- (void)voiceClient:(LunaVoiceClient *)client didReceiveOutputTranscript:(NSString *)text;
- (void)voiceClientDidInterrupt:(LunaVoiceClient *)client;
- (void)voiceClientDidCompleteTurn:(LunaVoiceClient *)client;
- (void)voiceClient:(LunaVoiceClient *)client didChangeStatus:(NSString *)status;
- (void)voiceClient:(LunaVoiceClient *)client didStopWithMessage:(NSString *)message;
@end

// Conversa por voz usando a Gemini Live API atraves do backend /voice.
// Captura PCM 16 kHz mono (AudioQueue), reproduz PCM 24 kHz mono (AudioQueue)
// e troca JSON pelo WebSocket. Fica em escuta continua: so o audio real do
// microfone e enviado, o microfone e pausado enquanto a Luna fala (sem eco) e
// volta sozinho a escutar quando a reproducao termina. Compativel com iOS 5.1
// / iPad 1 (armv7, ARC).
@interface LunaVoiceClient : NSObject

@property (nonatomic, weak) id<LunaVoiceClientDelegate> delegate;

- (id)initWithDelegate:(id<LunaVoiceClientDelegate>)delegate;
- (BOOL)isActive;
- (void)startWithBaseURL:(NSString *)baseURL;
- (void)stop;

@end
