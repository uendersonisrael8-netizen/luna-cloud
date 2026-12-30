#import "LunaVoiceClient.h"
#import "LunaVoiceSocket.h"
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <UIKit/UIKit.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Captura: buffers pequenos (50 ms). Reproducao: buffers maiores e mais
// numerous (6 x 100 ms) para o hardware lento do iPad 1 nao cortar palavras no
// meio; o excedente fica em _pendingOutput (RAM) e nunca e descartado.
static const UInt32 kLunaVoiceInputBufferBytes = 1600;   // 50 ms PCM 16 kHz mono int16
static const UInt32 kLunaVoiceOutputBufferBytes = 4800;  // 100 ms PCM 24 kHz mono int16
static const NSUInteger kLunaVoiceOutputBufferCount = 6;
static const NSUInteger kLunaVoiceMaxReconnects = 2;
static const NSUInteger kLunaVoiceMaxPendingBytes = 192000; // ~4 s de audio pendente (nao descarta)
// Jitter buffer (pre-buffer): acumula ~200 ms antes de ligar o AudioQueue, para
// o iPad 1 nao engolir o inicio da 1a frase enquanto o alto-falante inicializa.
static const NSUInteger kLunaVoicePrebufferBytes = kLunaVoiceOutputBufferBytes * 2;
static const NSTimeInterval kLunaVoiceConnectTimeout = 15.0;

// Formato PCM unico usado pela captura (16 kHz) e pela reproducao (24 kHz):
// Linear PCM 16-bit signed integer, little-endian, mono (1 canal).
// mBytesPerPacket/mBytesPerFrame = 2 garante o alinhamento byte a byte e evita
// ruido/estourado por buffer desalinhado no AudioQueue.
static AudioStreamBasicDescription LunaVoiceMakePCMFormat(Float64 sampleRate) {
    AudioStreamBasicDescription format;
    memset(&format, 0, sizeof(format));
    format.mSampleRate = sampleRate;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    format.mBytesPerPacket = 2;
    format.mFramesPerPacket = 1;
    format.mBytesPerFrame = 2;
    format.mChannelsPerFrame = 1;
    format.mBitsPerChannel = 16;
    return format;
}

static NSString *LunaVoiceBase64Encode(NSData *data) {
    if (data == nil || [data length] == 0) {
        return @"";
    }
    static const char table[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    NSUInteger length = [data length];
    NSUInteger outputLength = ((length + 2) / 3) * 4;
    char *output = (char *)malloc(outputLength);
    if (output == NULL) {
        return @"";
    }
    const unsigned char *bytes = (const unsigned char *)[data bytes];
    NSUInteger i = 0;
    NSUInteger o = 0;
    while (i + 2 < length) {
        unsigned int n = ((unsigned int)bytes[i] << 16) | ((unsigned int)bytes[i + 1] << 8) | (unsigned int)bytes[i + 2];
        output[o++] = table[(n >> 18) & 63];
        output[o++] = table[(n >> 12) & 63];
        output[o++] = table[(n >> 6) & 63];
        output[o++] = table[n & 63];
        i += 3;
    }
    if (i < length) {
        BOOL hasSecond = (i + 1 < length);
        unsigned int n = (unsigned int)bytes[i] << 16;
        if (hasSecond) {
            n |= (unsigned int)bytes[i + 1] << 8;
        }
        output[o++] = table[(n >> 18) & 63];
        output[o++] = table[(n >> 12) & 63];
        output[o++] = hasSecond ? table[(n >> 6) & 63] : (char)'=';
        output[o++] = (char)'=';
    }
    NSString *encoded = [[NSString alloc] initWithBytes:output length:outputLength encoding:NSASCIIStringEncoding];
    free(output);
    return encoded;
}

static NSData *LunaVoiceBase64Decode(NSString *string) {
    if (string == nil || [string length] == 0) {
        return nil;
    }
    NSData *input = [string dataUsingEncoding:NSASCIIStringEncoding];
    if (input == nil) {
        return nil;
    }
    const unsigned char *bytes = (const unsigned char *)[input bytes];
    NSUInteger length = [input length];
    NSMutableData *output = [NSMutableData dataWithCapacity:(length * 3) / 4];
    unsigned int buffer = 0;
    int bits = 0;
    for (NSUInteger i = 0; i < length; i++) {
        unsigned char c = bytes[i];
        int value = -1;
        if (c >= 'A' && c <= 'Z') {
            value = (int)(c - 'A');
        } else if (c >= 'a' && c <= 'z') {
            value = (int)(c - 'a') + 26;
        } else if (c >= '0' && c <= '9') {
            value = (int)(c - '0') + 52;
        } else if (c == '+') {
            value = 62;
        } else if (c == '/') {
            value = 63;
        } else if (c == '=') {
            break;
        } else {
            continue;
        }
        buffer = (buffer << 6) | (unsigned int)value;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            unsigned char out = (unsigned char)((buffer >> bits) & 0xFF);
            [output appendBytes:&out length:1];
        }
    }
    return output;
}

// Endpoint /debug-log no servidor, definido ao iniciar a conversa de voz.
static NSString *gLunaVoiceDebugURL = nil;

static void LunaVoiceSetDebugEndpoint(NSString *baseURL) {
    NSString *base = baseURL;
    while ([base hasSuffix:@"/"]) {
        base = [base substringToIndex:[base length] - 1];
    }
    gLunaVoiceDebugURL = [base stringByAppendingPathComponent:@"/debug-log"];
}

// Envia a etapa para o servidor (POST /debug-log). Na main thread usa envio
// assincrono para nao congelar a UI; em outras threads (voz) usa sincrono para
// garantir que a etapa chegue antes da acao seguinte.
static void LunaVoiceSendDebugStep(NSString *step) {
    @try {
        if (gLunaVoiceDebugURL == nil) {
            return;
        }
        NSURL *url = [NSURL URLWithString:gLunaVoiceDebugURL];
        if (url == nil) {
            return;
        }
        NSData *body = [NSJSONSerialization dataWithJSONObject:[NSDictionary dictionaryWithObject:(step != nil ? step : @"") forKey:@"mensagem"] options:0 error:NULL];
        if (body == nil) {
            return;
        }
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        request.HTTPMethod = @"POST";
        request.timeoutInterval = 2.5;
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = body;
        // Envio sincrono garante que a etapa chegue ao servidor ANTES de um
        // proximo passo (importante para diagnostico de crash no iPad 1).
        NSHTTPURLResponse *response = nil;
        NSError *error = nil;
        [NSURLConnection sendSynchronousRequest:request returningResponse:&response error:&error];
    } @catch (NSException *exception) {
    }
}

// Log de diagnostico passo a passo: grava em Documents/luna-voice-log.txt e
// envia cada etapa ao servidor via POST /debug-log, para identificar exatamente
// em que etapa o app para caso feche no iPad 1.
static void LunaVoiceLogStep(NSString *step) {
    LunaVoiceSendDebugStep(step);
    @try {
        NSArray *dirs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        if ([dirs count] == 0) {
            return;
        }
        NSString *path = [[dirs lastObject] stringByAppendingPathComponent:@"luna-voice-log.txt"];
        NSString *line = [NSString stringWithFormat:@"[%.0f] %@\n", ([[NSDate date] timeIntervalSince1970] * 1000.0), step];
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        if (data == nil) {
            return;
        }
        NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
        if (handle == nil) {
            [data writeToFile:path atomically:YES];
        } else {
            @try {
                [handle seekToEndOfFile];
                [handle writeData:data];
            } @catch (NSException *inner) {
            }
            [handle closeFile];
        }
    } @catch (NSException *exception) {
    }
}

@interface LunaVoiceClient () <LunaVoiceSocketDelegate> {
    AudioQueueRef _inputQueue;
    AudioQueueBufferRef _inputBuffers[3];
    AudioQueueRef _outputQueue;
    AudioQueueBufferRef _outputBuffers[kLunaVoiceOutputBufferCount];
    BOOL _outputBufferBusy[kLunaVoiceOutputBufferCount];
    NSMutableData *_pendingOutput;
    BOOL _audioSessionActive;

    // Thread dedicada: sessao de audio, AudioQueue e WebSocket rodam aqui,
    // nunca na main thread. A UI so e atualizada via dispatch para a main.
    NSThread *_voiceThread;
    CFRunLoopRef _voiceRunLoop;
    BOOL _voiceThreadStarted;
    dispatch_once_t _voiceThreadOnce;
}

@property (nonatomic, strong) LunaVoiceSocket *socket;
@property (nonatomic, copy) NSString *baseURL;
@property (nonatomic, copy) NSString *resumeHandle;
@property (nonatomic, assign) BOOL stopped;
@property (nonatomic, assign) BOOL ready;
@property (nonatomic, assign) BOOL connecting;
@property (nonatomic, assign) NSUInteger reconnectAttempts;
@property (nonatomic, strong) NSTimer *reconnectTimer;
@property (nonatomic, strong) NSTimer *playbackDrainTimer;
@property (nonatomic, strong) NSTimer *inputGuardTimer;
@property (nonatomic, strong) NSTimer *connectTimeoutTimer;
@property (nonatomic, assign) BOOL speaking;
@property (nonatomic, assign) BOOL suppressInput;
@property (nonatomic, assign) BOOL turnCompletePending;
@property (nonatomic, assign) NSUInteger responseCount;
@property (nonatomic, assign) BOOL playbackStarted;

- (void)ensureOutputQueueRunning;
- (void)handleInputBuffer:(AudioQueueBufferRef)buffer queue:(AudioQueueRef)queue;
- (void)handleOutputBuffer:(AudioQueueBufferRef)buffer queue:(AudioQueueRef)queue;
- (void)invalidateTimers;
- (void)beginSpeakingIfNeeded;
- (BOOL)isPlaybackDrained;
- (void)checkPlaybackDrain;
- (void)playbackDrainTimerFired:(NSTimer *)timer;
- (void)inputGuardTimerFired:(NSTimer *)timer;
- (void)connectTimeoutFired:(NSTimer *)timer;

- (void)ensureVoiceThread;
- (void)voiceThreadMain;
- (void)configureAudioSessionOnMainThread;
- (void)performOnVoiceThread:(dispatch_block_t)block;
- (BOOL)hasVoiceThread;
- (void)shutdownVoiceThread;
- (void)onMain:(dispatch_block_t)block;
- (void)cleanupNow;
- (void)beginConnection;

@end

static void LunaVoiceInputCallback(void *inUserData,
                                   AudioQueueRef inAQ,
                                   AudioQueueBufferRef inBuffer,
                                   const AudioTimeStamp *inStartTime,
                                   UInt32 inNumberPacketDescriptions,
                                   const AudioStreamPacketDescription *inPacketDescs) {
    // @autoreleasepool em thread continua: os NSData/NSString temporarios da
    // captura sao liberados a cada callback, evitando inchar a RAM ate o Jetsam.
    @autoreleasepool {
        LunaVoiceClient *client = (__bridge LunaVoiceClient *)inUserData;
        if (client != nil) {
            [client handleInputBuffer:inBuffer queue:inAQ];
        }
    }
}

static void LunaVoiceOutputCallback(void *inUserData,
                                    AudioQueueRef inAQ,
                                    AudioQueueBufferRef inBuffer) {
    @autoreleasepool {
        LunaVoiceClient *client = (__bridge LunaVoiceClient *)inUserData;
        if (client != nil) {
            [client handleOutputBuffer:inBuffer queue:inAQ];
        }
    }
}

@implementation LunaVoiceClient

- (id)initWithDelegate:(id<LunaVoiceClientDelegate>)delegate {
    self = [super init];
    if (self) {
        _delegate = delegate;
        _inputQueue = NULL;
        _outputQueue = NULL;
        _pendingOutput = nil;
        _audioSessionActive = NO;
        _stopped = YES;
        _speaking = NO;
        _suppressInput = NO;
        _turnCompletePending = NO;
        _voiceThread = nil;
        _voiceRunLoop = NULL;
        _voiceThreadStarted = NO;
    }
    return self;
}

- (BOOL)isActive {
    return !self.stopped;
}

- (void)dealloc {
    // Garantia final: se a thread de voz ainda existir, parada aqui (chamada C,
    // segura fora da run loop). A limpeza completa acontece em stop/finish.
    if (_voiceRunLoop != NULL) {
        CFRunLoopStop(_voiceRunLoop);
    }
}

#pragma mark - Threading

- (void)onMain:(dispatch_block_t)block {
    if (block == nil) {
        return;
    }
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

// No iPad 1 (iOS 7) uma thread/CFRunLoop propria derrubava o app logo apos a
// permissao. Por seguranca, todo o trabalho de voz roda na main thread via GCD
// (assincrono, sem bloquear a UI); os NSStream e AudioQueue usam a run loop da
// main, modelo comprovado no iOS 7. As helpers abaixo mantem as mesmas APIs para
// o restante do codigo, mas agora despacham para a main queue.
- (void)ensureVoiceThread {
}

- (void)voiceThreadMain {
}

- (BOOL)hasVoiceThread {
    return NO;
}

- (void)performOnVoiceThread:(dispatch_block_t)block {
    if (block == nil) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), block);
}

- (void)shutdownVoiceThread {
}

- (void)cleanupNow {
    [self invalidateTimers];
    LunaVoiceSocket *socket = self.socket;
    self.socket = nil;
    if (socket != nil) {
        [socket sendJSONObject:[NSDictionary dictionaryWithObject:@"stop" forKey:@"type"]];
        socket.delegate = nil;
        [socket close];
    }
    [self cleanupAudio];
}

#pragma mark - API publica

- (void)startWithBaseURL:(NSString *)baseURL {
    LunaVoiceSetDebugEndpoint(baseURL);
    LunaVoiceLogStep([NSString stringWithFormat:@"startWithBaseURL: iOS %@ modelo=%@", [[UIDevice currentDevice] systemVersion], baseURL]);
    if (!self.stopped) {
        return;
    }
    NSString *trimmed = baseURL != nil ? [baseURL stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    if ([trimmed length] == 0) {
        [self notifyStopWithMessage:@"O servidor ainda não está disponível. Aguarde a conexão e tente novamente."];
        return;
    }
    self.baseURL = trimmed;
    self.stopped = NO;
    self.ready = NO;
    self.connecting = YES;
    self.speaking = NO;
    self.suppressInput = NO;
    self.turnCompletePending = NO;
    self.resumeHandle = @"";
    self.reconnectAttempts = 0;
    [self notifyStatus:@"Conectando ao modo de voz..."];

    __weak LunaVoiceClient *weakSelf = self;
    [self requestRecordPermissionWithCompletion:^(BOOL granted) {
        LunaVoiceClient *strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.stopped) {
            return;
        }
        if (!granted) {
            LunaVoiceLogStep(@"permission: negada");
            [strongSelf finishWithMessage:@"Permissão de microfone negada. Ative o microfone em Ajustes e tente novamente. O chat por texto continua funcionando."];
            return;
        }
        LunaVoiceLogStep(@"permission: concedida (ou nao exigida no iOS 7)");
        // NAO ativamos a sessao de audio no toque: no iPad 1 (iOS 7) ativa-la
        // cedo derruba o app. A sessao e o microfone so sao ativados depois que
        // o WebSocket fica pronto (startAudioSessionAfterReady), quando o audio
        // e realmente necessario. Aqui so abrimos a conexao em segundo plano.
        [strongSelf performOnVoiceThread:^{
            [strongSelf beginConnection];
        }];
    }];
}

- (void)stop {
    if (self.stopped) {
        return;
    }
    self.stopped = YES;
    self.ready = NO;
    self.connecting = NO;
    self.speaking = NO;
    self.suppressInput = NO;
    self.turnCompletePending = NO;
    if ([self hasVoiceThread]) {
        [self performOnVoiceThread:^{
            [self cleanupNow];
            [self shutdownVoiceThread];
        }];
    } else {
        [self cleanupNow];
    }
}

- (void)beginConnection {
    if (self.stopped) {
        return;
    }
    LunaVoiceLogStep(@"beginConnection: thread de voz ativa, abrindo conexao");
    self.connecting = YES;
    @try {
        [self openSocket];
    } @catch (NSException *exception) {
        LunaVoiceLogStep([NSString stringWithFormat:@"EXC beginConnection: %@ %@", [exception name], [exception reason]]);
        [self finishWithMessage:@"Não foi possível iniciar a conversa de voz neste aparelho."];
    }
}

#pragma mark - Permissao e sessao de audio

- (void)requestRecordPermissionWithCompletion:(void (^)(BOOL granted))completion {
    // requestRecordPermission: e iOS 8+; chamado dinamicamente para compilar no SDK 7.1.
    AVAudioSession *session = [AVAudioSession sharedInstance];
    SEL selector = NSSelectorFromString(@"requestRecordPermission:");
    if ([session respondsToSelector:selector]) {
        typedef void (*LunaPermissionFn)(id, SEL, void (^)(BOOL));
        LunaPermissionFn fn = (LunaPermissionFn)[session methodForSelector:selector];
        if (fn != NULL) {
            void (^handler)(BOOL) = ^(BOOL granted) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(granted);
                });
            };
            void (^heapHandler)(BOOL) = [handler copy];
            fn(session, selector, heapHandler);
            return;
        }
    }
    completion(YES);
}

- (BOOL)activateAudioSessionWithError:(NSString **)errorMessage {
    if (_audioSessionActive) {
        return YES;
    }
    double iosVersion = [[[UIDevice currentDevice] systemVersion] doubleValue];
    if (iosVersion < 8.0) {
        // iOS 7: [AVAudioSession setActive:YES] crasha neste aparelho (crash nativo
        // capturado pelo log antes desta linha). Usa a AudioSession legada do
        // AudioToolbox, a mesma que o AudioQueue usa por baixo, estavel no iPad 1.
        LunaVoiceLogStep(@"audio: iOS 7 usando AudioSession legada (AudioToolbox)");
        AudioSessionInitialize(NULL, NULL, NULL, NULL);
        UInt32 category = kAudioSessionCategory_PlayAndRecord;
        OSStatus s = AudioSessionSetProperty(kAudioSessionProperty_AudioCategory, sizeof(category), &category);
        if (s != noErr) {
            LunaVoiceLogStep([NSString stringWithFormat:@"audio: category legada falhou status=%d", (int)s]);
            if (errorMessage != NULL) {
                *errorMessage = @"Não foi possível configurar o áudio para o modo de voz neste aparelho.";
            }
            return NO;
        }
        UInt32 route = kAudioSessionOverrideAudioRoute_Speaker;
        AudioSessionSetProperty(kAudioSessionProperty_OverrideAudioRoute, sizeof(route), &route);
        OSStatus a = AudioSessionSetActive(true);
        LunaVoiceLogStep([NSString stringWithFormat:@"audio: AudioSessionSetActive(%d)", (int)a]);
        if (a != noErr) {
            if (errorMessage != NULL) {
                *errorMessage = @"Não foi possível ativar o áudio para o modo de voz neste aparelho.";
            }
            return NO;
        }
        // Reafirma o alto-falante apos ativar: no iOS 7 sem isso o som pode sair
        // abafado no fone/receptor interno em vez do alto-falante principal.
        UInt32 routeAfter = kAudioSessionOverrideAudioRoute_Speaker;
        AudioSessionSetProperty(kAudioSessionProperty_OverrideAudioRoute, sizeof(routeAfter), &routeAfter);
        _audioSessionActive = YES;
        LunaVoiceLogStep(@"audio: sessao legada ativa (PlayAndRecord + speaker)");
        return YES;
    }
    // iOS 8+: AVAudioSession moderna.
    LunaVoiceLogStep(@"audio: setCategory PlayAndRecord");
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *error = nil;
    if (![session setCategory:AVAudioSessionCategoryPlayAndRecord error:&error]) {
        LunaVoiceLogStep([NSString stringWithFormat:@"audio: setCategory falhou: %@", [error localizedDescription]]);
        if (errorMessage != NULL) {
            *errorMessage = @"Não foi possível configurar o áudio para o modo de voz neste aparelho.";
        }
        return NO;
    }
    if ([session respondsToSelector:@selector(overrideOutputAudioPort:error:)]) {
        [session overrideOutputAudioPort:AVAudioSessionPortOverrideSpeaker error:NULL];
    }
    LunaVoiceLogStep(@"audio: setActive YES");
    if (![session setActive:YES error:&error]) {
        LunaVoiceLogStep([NSString stringWithFormat:@"audio: setActive falhou: %@", [error localizedDescription]]);
        if (errorMessage != NULL) {
            *errorMessage = @"Não foi possível ativar o áudio para o modo de voz neste aparelho.";
        }
        return NO;
    }
    _audioSessionActive = YES;
    LunaVoiceLogStep(@"audio: sessao ativa (PlayAndRecord)");
    return YES;
}

// Configura a AVAudioSession na main thread (exigido no iOS 7) antes de
// iniciar qualquer captura/gravador, com @try/@catch e log de diagnostico.
- (void)configureAudioSessionOnMainThread {
    if ([NSThread isMainThread] == NO) {
        dispatch_sync(dispatch_get_main_queue(), ^{
            [self configureAudioSessionOnMainThread];
        });
        return;
    }
    LunaVoiceLogStep(@"audio: configurando AVAudioSession na main thread");
    @try {
        NSString *error = nil;
        if ([self activateAudioSessionWithError:&error]) {
            LunaVoiceLogStep(@"audio: AVAudioSession ativa na main thread");
        } else {
            LunaVoiceLogStep([NSString stringWithFormat:@"audio: AVAudioSession indisponivel: %@", error]);
        }
    } @catch (NSException *exception) {
        LunaVoiceLogStep([NSString stringWithFormat:@"EXC audio session: %@ %@", [exception name], [exception reason]]);
    }
}

- (void)deactivateAudioSession {
    if (!_audioSessionActive) {
        return;
    }
    _audioSessionActive = NO;
    double iosVersion = [[[UIDevice currentDevice] systemVersion] doubleValue];
    if (iosVersion < 8.0) {
        AudioSessionSetActive(false);
        return;
    }
    AVAudioSession *session = [AVAudioSession sharedInstance];
    if ([session respondsToSelector:@selector(setActive:withOptions:error:)]) {
        [session setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:NULL];
    } else {
        [session setActive:NO error:NULL];
    }
}

- (void)cleanupAudio {
    [self disposeInputQueue];
    [self disposeOutputQueue];
    [self deactivateAudioSession];
}

#pragma mark - Captura (microfone -> PCM 16 kHz)

- (BOOL)createInputQueueWithError:(NSString **)errorMessage {
    if (_inputQueue != NULL) {
        return YES;
    }
    // Captura de microfone em PCM 16 kHz mono int16 (mesmo formato da saida,
    // apenas a taxa difere), buffers pequenos (50 ms), o formato de menor
    // consumo de RAM para o iPad 1 (256 MB).
    AudioStreamBasicDescription format = LunaVoiceMakePCMFormat(16000.0);
    LunaVoiceLogStep(@"mic: AudioQueueNewInput (16 kHz mono)");
    CFRunLoopRef runLoop = _voiceRunLoop != NULL ? _voiceRunLoop : CFRunLoopGetMain();
    OSStatus status = AudioQueueNewInput(&format,
                                         LunaVoiceInputCallback,
                                         (__bridge void *)self,
                                         runLoop,
                                         kCFRunLoopCommonModes,
                                         0,
                                         &_inputQueue);
    if (status != noErr || _inputQueue == NULL) {
        _inputQueue = NULL;
        LunaVoiceLogStep([NSString stringWithFormat:@"mic: AudioQueueNewInput falhou status=%d", (int)status]);
        if (errorMessage != NULL) {
            *errorMessage = @"Não foi possível iniciar a captura do microfone neste aparelho.";
        }
        return NO;
    }

    for (int i = 0; i < 3; i++) {
        _inputBuffers[i] = NULL;
        status = AudioQueueAllocateBuffer(_inputQueue, kLunaVoiceInputBufferBytes, &_inputBuffers[i]);
        if (status != noErr || _inputBuffers[i] == NULL) {
            [self disposeInputQueue];
            if (errorMessage != NULL) {
                *errorMessage = @"Não foi possível preparar o microfone para o modo de voz.";
            }
            return NO;
        }
        AudioQueueEnqueueBuffer(_inputQueue, _inputBuffers[i], 0, NULL);
    }

    status = AudioQueueStart(_inputQueue, NULL);
    if (status != noErr) {
        [self disposeInputQueue];
        LunaVoiceLogStep([NSString stringWithFormat:@"mic: AudioQueueStart falhou status=%d", (int)status]);
        if (errorMessage != NULL) {
            *errorMessage = @"Não foi possível iniciar o microfone. Feche outros aplicativos que estejam usando o áudio e tente novamente.";
        }
        return NO;
    }
    LunaVoiceLogStep(@"mic: AudioQueueStart OK, capturando");
    return YES;
}

- (void)disposeInputQueue {
    if (_inputQueue == NULL) {
        return;
    }
    AudioQueueRef queue = _inputQueue;
    _inputQueue = NULL;
    AudioQueueStop(queue, true);
    AudioQueueDispose(queue, true);
    for (int i = 0; i < 3; i++) {
        _inputBuffers[i] = NULL;
    }
}

- (void)handleInputBuffer:(AudioQueueBufferRef)buffer queue:(AudioQueueRef)queue {
    if (queue != _inputQueue || buffer == NULL) {
        return;
    }
    if (!self.stopped && self.ready && !self.suppressInput && [self.socket isOpen]) {
        UInt32 byteCount = buffer->mAudioDataByteSize;
        if (byteCount >= 2 && buffer->mAudioData != NULL) {
            byteCount -= (byteCount % 2);
            NSData *pcm = [NSData dataWithBytes:buffer->mAudioData length:(NSUInteger)byteCount];
            NSString *base64 = LunaVoiceBase64Encode(pcm);
            if ([base64 length] > 0) {
                [self.socket sendJSONObject:[NSDictionary dictionaryWithObjectsAndKeys:
                    @"audio", @"type",
                    base64, @"data",
                    nil]];
            }
        }
    }
    if (_inputQueue == queue) {
        AudioQueueEnqueueBuffer(queue, buffer, 0, NULL);
    }
}

#pragma mark - Reproducao (PCM 24 kHz -> alto-falante)

- (BOOL)createOutputQueueWithError:(NSString **)errorMessage {
    if (_outputQueue != NULL) {
        return YES;
    }
    // Reproducao em PCM 24 kHz mono int16 (mesmo formato da captura, apenas a
    // taxa difere), alinhado ao que o servidor envia (VOZ_TAXA_SAIDA=24000).
    AudioStreamBasicDescription format = LunaVoiceMakePCMFormat(24000.0);
    CFRunLoopRef runLoop = _voiceRunLoop != NULL ? _voiceRunLoop : CFRunLoopGetMain();
    OSStatus status = AudioQueueNewOutput(&format,
                                          LunaVoiceOutputCallback,
                                          (__bridge void *)self,
                                          runLoop,
                                          kCFRunLoopCommonModes,
                                          0,
                                          &_outputQueue);
    if (status != noErr || _outputQueue == NULL) {
        _outputQueue = NULL;
        if (errorMessage != NULL) {
            *errorMessage = @"Não foi possível preparar a reprodução de voz neste aparelho.";
        }
        return NO;
    }
    for (NSUInteger i = 0; i < kLunaVoiceOutputBufferCount; i++) {
        _outputBuffers[i] = NULL;
        _outputBufferBusy[i] = NO;
        status = AudioQueueAllocateBuffer(_outputQueue, kLunaVoiceOutputBufferBytes, &_outputBuffers[i]);
        if (status != noErr || _outputBuffers[i] == NULL) {
            [self disposeOutputQueue];
            if (errorMessage != NULL) {
                *errorMessage = @"Não foi possível preparar a reprodução de voz neste aparelho.";
            }
            return NO;
        }
    }
    _pendingOutput = [NSMutableData data];
    return YES;
}

- (void)disposeOutputQueue {
    if (_outputQueue != NULL) {
        AudioQueueRef queue = _outputQueue;
        _outputQueue = NULL;
        AudioQueueStop(queue, true);
        AudioQueueFlush(queue);
        AudioQueueDispose(queue, true);
    }
    for (NSUInteger i = 0; i < kLunaVoiceOutputBufferCount; i++) {
        _outputBuffers[i] = NULL;
        _outputBufferBusy[i] = NO;
    }
    _pendingOutput = nil;
}

- (void)stopPlayback {
    if (_outputQueue != NULL) {
        AudioQueueRef queue = _outputQueue;
        AudioQueueStop(queue, true);
        AudioQueueFlush(queue);
        for (NSUInteger i = 0; i < kLunaVoiceOutputBufferCount; i++) {
            _outputBufferBusy[i] = NO;
        }
    }
    if (_pendingOutput != nil) {
        [_pendingOutput setLength:0];
    }
}

// Garante que o AudioQueue de saida esteja rodando antes/depois de enfileirar.
// No iPad 1 (iOS 7), apos a 1a fala a fila para sozinha (underrun); sem este
// re-start a 2a resposta de audio nunca toca. Loga o inicio da reproducao.
- (void)ensureOutputQueueRunning {
    if (_outputQueue == NULL) {
        return;
    }
    UInt32 running = 0;
    UInt32 runningSize = (UInt32)sizeof(running);
    if (AudioQueueGetProperty(_outputQueue, kAudioQueueProperty_IsRunning, &running, &runningSize) == noErr && running == 0) {
        OSStatus s = AudioQueueStart(_outputQueue, NULL);
        LunaVoiceLogStep([NSString stringWithFormat:@"play: AudioQueueStart resposta#%lu status=%d", (unsigned long)self.responseCount, (int)s]);
    }
}

- (void)pumpOutputForce:(BOOL)force {
    if (self.stopped || _outputQueue == NULL || _pendingOutput == nil) {
        return;
    }
    while ([_pendingOutput length] >= kLunaVoiceOutputBufferBytes) {
        NSInteger freeIndex = -1;
        for (NSUInteger i = 0; i < kLunaVoiceOutputBufferCount; i++) {
            if (!_outputBufferBusy[i]) {
                freeIndex = (NSInteger)i;
                break;
            }
        }
        if (freeIndex < 0) {
            break;
        }
        AudioQueueBufferRef buffer = _outputBuffers[(NSUInteger)freeIndex];
        if (buffer == NULL) {
            break;
        }
        UInt32 chunk = kLunaVoiceOutputBufferBytes;
        memcpy(buffer->mAudioData, [_pendingOutput bytes], (size_t)chunk);
        buffer->mAudioDataByteSize = chunk;
        [_pendingOutput replaceBytesInRange:NSMakeRange(0, (NSUInteger)chunk) withBytes:NULL length:0];
        _outputBufferBusy[(NSUInteger)freeIndex] = YES;
        OSStatus status = AudioQueueEnqueueBuffer(_outputQueue, buffer, 0, NULL);
        if (status != noErr) {
            _outputBufferBusy[(NSUInteger)freeIndex] = NO;
            break;
        }
    }
    if (force && [_pendingOutput length] >= 2) {
        NSInteger freeIndex = -1;
        for (NSUInteger i = 0; i < kLunaVoiceOutputBufferCount; i++) {
            if (!_outputBufferBusy[i]) {
                freeIndex = (NSInteger)i;
                break;
            }
        }
        if (freeIndex >= 0) {
            AudioQueueBufferRef buffer = _outputBuffers[(NSUInteger)freeIndex];
            NSUInteger pendingLength = [_pendingOutput length];
            if (buffer != NULL && pendingLength >= 2) {
                UInt32 chunk = (UInt32)(pendingLength - (pendingLength % 2));
                if (chunk > kLunaVoiceOutputBufferBytes) {
                    chunk = kLunaVoiceOutputBufferBytes;
                }
                memcpy(buffer->mAudioData, [_pendingOutput bytes], (size_t)chunk);
                buffer->mAudioDataByteSize = chunk;
                [_pendingOutput replaceBytesInRange:NSMakeRange(0, (NSUInteger)chunk) withBytes:NULL length:0];
                _outputBufferBusy[(NSUInteger)freeIndex] = YES;
                OSStatus status = AudioQueueEnqueueBuffer(_outputQueue, buffer, 0, NULL);
                if (status != noErr) {
                    _outputBufferBusy[(NSUInteger)freeIndex] = NO;
                }
            }
        }
    }
    [self ensureOutputQueueRunning];
}

- (void)enqueuePlaybackData:(NSData *)pcm {
    if (self.stopped || pcm == nil || [pcm length] < 2) {
        return;
    }
    if (_outputQueue == NULL || _pendingOutput == nil) {
        return;
    }
    [_pendingOutput appendData:pcm];
    // Limita atraso maximo em cerca de 1 segundo de audio pendente.
    if ([_pendingOutput length] > kLunaVoiceMaxPendingBytes) {
        NSUInteger excess = [_pendingOutput length] - kLunaVoiceMaxPendingBytes;
        excess -= excess % 2;
        [_pendingOutput replaceBytesInRange:NSMakeRange(0, excess) withBytes:NULL length:0];
    }
    // Jitter buffer: so liga a fila e comeca a tocar ao alto-falante depois de
    // acumular ~200 ms de som, para o hardware lento nao engolir o comeco da
    // primeira frase enquanto o AudioQueue inicializa.
    if (!self.playbackStarted && [_pendingOutput length] >= kLunaVoicePrebufferBytes) {
        self.playbackStarted = YES;
        LunaVoiceLogStep(@"play: pre-buffer cheio (~200ms), iniciando reproducao no AudioQueue");
    }
    if (self.playbackStarted) {
        [self pumpOutputForce:NO];
    }
}

- (void)handleOutputBuffer:(AudioQueueBufferRef)buffer queue:(AudioQueueRef)queue {
    if (queue != _outputQueue || buffer == NULL) {
        return;
    }
    for (NSUInteger i = 0; i < kLunaVoiceOutputBufferCount; i++) {
        if (_outputBuffers[i] == buffer) {
            _outputBufferBusy[i] = NO;
            break;
        }
    }
    if (!self.stopped) {
        [self pumpOutputForce:NO];
        [self checkPlaybackDrain];
    }
}

- (void)beginSpeakingIfNeeded {
    if (self.speaking) {
        return;
    }
    self.responseCount += 1;
    self.playbackStarted = NO;
    LunaVoiceLogStep([NSString stringWithFormat:@"play: resposta #%lu - microfone mudo, audio da Luna chegando", (unsigned long)self.responseCount]);
    // No iOS 7 o AudioQueue de saida fica "travado em running" apos a 1a fala e
    // nao reproduz as seguintes. A fila e recriada UMA vez por turno (no inicio
    // da resposta) e NUNCA no meio da fala: so destrói quando a reproducao
    // anterior ja terminou (fila drenada), para nao cortar buffers tocando.
    if (self.responseCount > 1 && [self isPlaybackDrained]) {
        LunaVoiceLogStep([NSString stringWithFormat:@"play: recriando AudioQueue de saida para resposta #%lu", (unsigned long)self.responseCount]);
        [self disposeOutputQueue];
        NSString *error = nil;
        if (![self createOutputQueueWithError:&error]) {
            LunaVoiceLogStep([NSString stringWithFormat:@"play: falha ao recriar saida: %@", error]);
        }
    }
    self.speaking = YES;
    // O iPad 1 nao tem cancelamento de eco confiavel no AudioQueue: enquanto
    // a Luna fala, o microfone continua capturando, mas nao e enviado ao
    // servidor. Assim ela nunca responde ao proprio audio do alto-falante.
    self.suppressInput = YES;
    self.turnCompletePending = NO;
    [self.inputGuardTimer invalidate];
    self.inputGuardTimer = nil;
    [self notifyStatus:@"Luna está falando..."];
}

- (BOOL)isPlaybackDrained {
    if (_pendingOutput != nil && [_pendingOutput length] >= 2) {
        return NO;
    }
    for (NSUInteger i = 0; i < kLunaVoiceOutputBufferCount; i++) {
        if (_outputBufferBusy[i]) {
            return NO;
        }
    }
    return YES;
}

- (void)checkPlaybackDrain {
    if (self.stopped || !self.speaking || !self.turnCompletePending) {
        return;
    }
    // Reforca o envio do ultimo trecho parcial (< 50 ms) sempre que um buffer
    // fica livre; sem isso, um resto pendente poderia nunca ser reproduzido e o
    // estado de escuta nao voltaria sozinho.
    [self pumpOutputForce:YES];
    if (![self isPlaybackDrained]) {
        if (self.playbackDrainTimer == nil) {
            self.playbackDrainTimer = [NSTimer scheduledTimerWithTimeInterval:0.05
                                                                       target:self
                                                                     selector:@selector(playbackDrainTimerFired:)
                                                                     userInfo:nil
                                                                      repeats:YES];
        }
        return;
    }
    [self.playbackDrainTimer invalidate];
    self.playbackDrainTimer = nil;
    // Esvazia a fila intermediaria ao fim do turno para nao crescer durante a
    // conversa (os bytes ja foram consumidos pelo AudioQueue).
    if (_pendingOutput != nil) {
        [_pendingOutput setLength:0];
    }
    self.turnCompletePending = NO;
    self.speaking = NO;
    // Pequena pausa apos o ultimo buffer para o eco do alto-falante sumir;
    // depois disso o microfone volta sozinho ao estado de escuta.
    [self.inputGuardTimer invalidate];
    self.inputGuardTimer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                            target:self
                                                          selector:@selector(inputGuardTimerFired:)
                                                          userInfo:nil
                                                           repeats:NO];
}

- (void)playbackDrainTimerFired:(NSTimer *)timer {
    [self checkPlaybackDrain];
}

- (void)inputGuardTimerFired:(NSTimer *)timer {
    self.inputGuardTimer = nil;
    if (self.stopped || !self.ready || self.speaking) {
        return;
    }
    self.suppressInput = NO;
    LunaVoiceLogStep([NSString stringWithFormat:@"play: resposta #%lu terminou, microfone destravado (ouvindo novamente)", (unsigned long)self.responseCount]);
    LunaVoiceClient *self0 = self;
    [self onMain:^{
        if (self0.stopped) {
            return;
        }
        id<LunaVoiceClientDelegate> delegate = self0.delegate;
        if (delegate != nil && [delegate respondsToSelector:@selector(voiceClientDidCompleteTurn:)]) {
            [delegate voiceClientDidCompleteTurn:self0];
        }
    }];
}

#pragma mark - Conexao WebSocket

- (NSString *)webSocketURLString {
    NSString *base = [self.baseURL copy];
    while ([base hasSuffix:@"/"]) {
        base = [base substringToIndex:[base length] - 1];
    }
    if ([[base lowercaseString] hasPrefix:@"https://"]) {
        base = [@"wss://" stringByAppendingString:[base substringFromIndex:8]];
    } else if ([[base lowercaseString] hasPrefix:@"http://"]) {
        base = [@"ws://" stringByAppendingString:[base substringFromIndex:7]];
    } else if (![[base lowercaseString] hasPrefix:@"wss://"] && ![[base lowercaseString] hasPrefix:@"ws://"]) {
        return nil;
    }
    NSString *urlString = [base stringByAppendingString:@"/voice"];
    if ([self.resumeHandle length] > 0) {
        NSString *encoded = [self.resumeHandle stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
        encoded = [encoded stringByReplacingOccurrencesOfString:@"/" withString:@"%2F"];
        encoded = [encoded stringByReplacingOccurrencesOfString:@"=" withString:@"%3D"];
        urlString = [urlString stringByAppendingFormat:@"?resume=%@", encoded];
    }
    return urlString;
}

- (void)openSocket {
    if (self.stopped) {
        return;
    }
    NSString *urlString = [self webSocketURLString];
    if (urlString == nil) {
        [self finishWithMessage:@"Endereço de voz inválido. Verifique o servidor nas configurações."];
        return;
    }
    LunaVoiceSocket *socket = [[LunaVoiceSocket alloc] initWithURLString:urlString];
    if (socket == nil) {
        [self finishWithMessage:@"Não foi possível preparar a conexão de voz com o servidor."];
        return;
    }
    socket.delegate = self;
    self.socket = socket;
    self.connecting = YES;
    // Timeout leve: se o servidor nao responder, encerra sem travar a UI.
    [self.connectTimeoutTimer invalidate];
    self.connectTimeoutTimer = [NSTimer scheduledTimerWithTimeInterval:kLunaVoiceConnectTimeout
                                                                target:self
                                                              selector:@selector(connectTimeoutFired:)
                                                              userInfo:nil
                                                               repeats:NO];
    LunaVoiceLogStep([NSString stringWithFormat:@"openSocket: conectando WebSocket a %@", urlString]);
    @try {
        [socket connect];
    } @catch (NSException *exception) {
        LunaVoiceLogStep([NSString stringWithFormat:@"EXC openSocket: %@ %@", [exception name], [exception reason]]);
        [self finishWithMessage:@"Não foi possível abrir a conexão de voz com o servidor."];
    }
}

- (void)connectTimeoutFired:(NSTimer *)timer {
    self.connectTimeoutTimer = nil;
    if (self.stopped || self.ready) {
        return;
    }
    [self finishWithMessage:@"A conexão de voz demorou para responder. Toque no microfone para tentar novamente."];
}

- (void)startAudioSessionAfterReady {
    LunaVoiceLogStep(@"audio: iniciando sessao de audio (AVAudioSession)");
    NSString *error = nil;
    @try {
        if (![self activateAudioSessionWithError:&error]) {
            LunaVoiceLogStep([NSString stringWithFormat:@"audio: falha na sessao: %@", error]);
            [self finishWithMessage:error];
            return;
        }
        LunaVoiceLogStep(@"audio: sessao ativa, criando fila de saida");
        if (![self createOutputQueueWithError:&error]) {
            LunaVoiceLogStep([NSString stringWithFormat:@"audio: falha na saida: %@", error]);
            [self finishWithMessage:error];
            return;
        }
        LunaVoiceLogStep(@"audio: saida pronta, iniciando microfone");
        if (![self createInputQueueWithError:&error]) {
            LunaVoiceLogStep([NSString stringWithFormat:@"audio: falha no microfone: %@", error]);
            [self finishWithMessage:error];
            return;
        }
        LunaVoiceLogStep(@"audio: microfone iniciado, pronta para conversar");
    } @catch (NSException *exception) {
        LunaVoiceLogStep([NSString stringWithFormat:@"EXC audio: %@ %@", [exception name], [exception reason]]);
        [self finishWithMessage:@"Não foi possível preparar o áudio para o modo de voz neste aparelho."];
    }
}

- (void)voiceSocketDidOpen:(LunaVoiceSocket *)socket {
    if (socket != self.socket || self.stopped) {
        return;
    }
}

- (void)voiceSocket:(LunaVoiceSocket *)socket didReceiveMessageData:(NSData *)data {
    if (socket != self.socket || self.stopped || data == nil) {
        return;
    }
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        return;
    }
    NSDictionary *message = (NSDictionary *)parsed;
    id typeValue = [message objectForKey:@"type"];
    if (![typeValue isKindOfClass:[NSString class]]) {
        return;
    }
    NSString *type = (NSString *)typeValue;

    if ([type isEqualToString:@"ready"]) {
        [self.connectTimeoutTimer invalidate];
        self.connectTimeoutTimer = nil;
        self.connecting = NO;
        self.reconnectAttempts = 0;
        self.speaking = NO;
        self.suppressInput = NO;
        self.turnCompletePending = NO;
        [self invalidateTimers];
        if (!self.ready) {
            self.ready = YES;
            [self startAudioSessionAfterReady];
            if (self.stopped) {
                return;
            }
        }
        LunaVoiceClient *self0 = self;
        [self onMain:^{
            if (self0.stopped) {
                return;
            }
            id<LunaVoiceClientDelegate> delegate = self0.delegate;
            if (delegate != nil && [delegate respondsToSelector:@selector(voiceClientDidBecomeReady:)]) {
                [delegate voiceClientDidBecomeReady:self0];
            }
        }];
    } else if ([type isEqualToString:@"reconnecting"]) {
        self.ready = NO;
        self.speaking = NO;
        self.suppressInput = NO;
        self.turnCompletePending = NO;
        [self invalidateTimers];
        [self disposeInputQueue];
        [self stopPlayback];
        [self notifyStatus:@"Reconectando a voz..."];
    } else if ([type isEqualToString:@"audio"]) {
        id dataValue = [message objectForKey:@"data"];
        if ([dataValue isKindOfClass:[NSString class]]) {
            NSData *pcm = LunaVoiceBase64Decode((NSString *)dataValue);
            if (pcm != nil && [pcm length] >= 2) {
                [self beginSpeakingIfNeeded];
                [self enqueuePlaybackData:pcm];
            }
        }
    } else if ([type isEqualToString:@"input_transcript"]) {
        id textValue = [message objectForKey:@"text"];
        if ([textValue isKindOfClass:[NSString class]] && [(NSString *)textValue length] > 0) {
            if (!self.speaking) {
                [self notifyStatus:@"Ouvindo você..."];
            }
            NSString *text = (NSString *)textValue;
            LunaVoiceClient *self0 = self;
            [self onMain:^{
                if (self0.stopped) {
                    return;
                }
                id<LunaVoiceClientDelegate> delegate = self0.delegate;
                if (delegate != nil && [delegate respondsToSelector:@selector(voiceClient:didReceiveInputTranscript:)]) {
                    [delegate voiceClient:self0 didReceiveInputTranscript:text];
                }
            }];
        }
    } else if ([type isEqualToString:@"output_transcript"]) {
        id textValue = [message objectForKey:@"text"];
        if ([textValue isKindOfClass:[NSString class]] && [(NSString *)textValue length] > 0) {
            [self beginSpeakingIfNeeded];
            NSString *text = (NSString *)textValue;
            LunaVoiceClient *self0 = self;
            [self onMain:^{
                if (self0.stopped) {
                    return;
                }
                id<LunaVoiceClientDelegate> delegate = self0.delegate;
                if (delegate != nil && [delegate respondsToSelector:@selector(voiceClient:didReceiveOutputTranscript:)]) {
                    [delegate voiceClient:self0 didReceiveOutputTranscript:text];
                }
            }];
        }
    } else if ([type isEqualToString:@"interrupted"]) {
        [self invalidateTimers];
        self.speaking = NO;
        self.suppressInput = NO;
        self.turnCompletePending = NO;
        [self stopPlayback];
        LunaVoiceClient *self0 = self;
        [self onMain:^{
            if (self0.stopped) {
                return;
            }
            id<LunaVoiceClientDelegate> delegate = self0.delegate;
            if (delegate != nil && [delegate respondsToSelector:@selector(voiceClientDidInterrupt:)]) {
                [delegate voiceClientDidInterrupt:self0];
            }
        }];
    } else if ([type isEqualToString:@"turn_complete"]) {
        [self pumpOutputForce:YES];
        if (self.speaking) {
            self.turnCompletePending = YES;
            [self checkPlaybackDrain];
        } else {
            LunaVoiceClient *self0 = self;
            [self onMain:^{
                if (self0.stopped) {
                    return;
                }
                id<LunaVoiceClientDelegate> delegate = self0.delegate;
                if (delegate != nil && [delegate respondsToSelector:@selector(voiceClientDidCompleteTurn:)]) {
                    [delegate voiceClientDidCompleteTurn:self0];
                }
            }];
        }
    } else if ([type isEqualToString:@"resumption"]) {
        id resumableValue = [message objectForKey:@"resumable"];
        id handleValue = [message objectForKey:@"handle"];
        if ([resumableValue isKindOfClass:[NSNumber class]] && [(NSNumber *)resumableValue boolValue] &&
            [handleValue isKindOfClass:[NSString class]] && [(NSString *)handleValue length] > 0) {
            self.resumeHandle = (NSString *)handleValue;
        }
    } else if ([type isEqualToString:@"go_away"]) {
        [self notifyStatus:@"Renovando a conexão de voz..."];
    } else if ([type isEqualToString:@"notice"]) {
        id textValue = [message objectForKey:@"message"];
        NSString *text = ([textValue isKindOfClass:[NSString class]] && [(NSString *)textValue length] > 0)
            ? (NSString *)textValue
            : @"Conversa de voz encerrada.";
        [self finishWithMessage:text];
    } else if ([type isEqualToString:@"error"]) {
        id textValue = [message objectForKey:@"message"];
        NSString *text = ([textValue isKindOfClass:[NSString class]] && [(NSString *)textValue length] > 0)
            ? (NSString *)textValue
            : @"Não foi possível continuar a conversa de voz.";
        [self finishWithMessage:text];
    } else if ([type isEqualToString:@"closed"]) {
        [self finishWithMessage:@"Conversa de voz encerrada."];
    }
}

- (void)voiceSocket:(LunaVoiceSocket *)socket didCloseWithError:(NSString *)errorMessage {
    if (socket != self.socket) {
        return;
    }
    self.socket = nil;
    self.ready = NO;
    self.speaking = NO;
    self.suppressInput = NO;
    self.turnCompletePending = NO;
    [self invalidateTimers];
    [self disposeInputQueue];
    [self disposeOutputQueue];
    if (self.stopped) {
        return;
    }
    if (self.reconnectAttempts < kLunaVoiceMaxReconnects) {
        self.reconnectAttempts += 1;
        [self notifyStatus:@"Conexão de voz caiu. Reconectando..."];
        [self.reconnectTimer invalidate];
        NSTimeInterval delay = 1.5 * (NSTimeInterval)self.reconnectAttempts;
        self.reconnectTimer = [NSTimer scheduledTimerWithTimeInterval:delay
                                                               target:self
                                                             selector:@selector(reconnectTimerFired:)
                                                             userInfo:nil
                                                              repeats:NO];
        return;
    }
    NSString *message = (errorMessage != nil && [errorMessage length] > 0)
        ? errorMessage
        : @"A conexão de voz foi encerrada. Toque no microfone para tentar novamente.";
    [self finishWithMessage:message];
}

- (void)reconnectTimerFired:(NSTimer *)timer {
    self.reconnectTimer = nil;
    if (self.stopped) {
        return;
    }
    [self openSocket];
}

#pragma mark - Notificacoes e encerramento

- (void)invalidateTimers {
    [self.reconnectTimer invalidate];
    self.reconnectTimer = nil;
    [self.playbackDrainTimer invalidate];
    self.playbackDrainTimer = nil;
    [self.inputGuardTimer invalidate];
    self.inputGuardTimer = nil;
    [self.connectTimeoutTimer invalidate];
    self.connectTimeoutTimer = nil;
}

- (void)notifyStatus:(NSString *)status {
    NSString *text = status;
    [self onMain:^{
        id<LunaVoiceClientDelegate> delegate = self.delegate;
        if (delegate != nil && [delegate respondsToSelector:@selector(voiceClient:didChangeStatus:)]) {
            [delegate voiceClient:self didChangeStatus:text];
        }
    }];
}

- (void)notifyStopWithMessage:(NSString *)message {
    NSString *text = message;
    [self onMain:^{
        id<LunaVoiceClientDelegate> delegate = self.delegate;
        if (delegate != nil && [delegate respondsToSelector:@selector(voiceClient:didStopWithMessage:)]) {
            [delegate voiceClient:self didStopWithMessage:text];
        }
    }];
}

- (void)finishWithMessage:(NSString *)message {
    if (self.stopped) {
        return;
    }
    self.stopped = YES;
    self.ready = NO;
    self.connecting = NO;
    self.speaking = NO;
    self.suppressInput = NO;
    self.turnCompletePending = NO;
    NSString *finalMessage = (message != nil && [message length] > 0)
        ? message
        : @"Conversa de voz encerrada.";
    if ([self hasVoiceThread]) {
        [self performOnVoiceThread:^{
            [self cleanupNow];
            [self shutdownVoiceThread];
        }];
    } else {
        [self cleanupNow];
    }
    [self notifyStopWithMessage:finalMessage];
}

@end