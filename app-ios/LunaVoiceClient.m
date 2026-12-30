#import "LunaVoiceClient.h"
#import "LunaVoiceSocket.h"
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#include <stdlib.h>
#include <string.h>

static const UInt32 kLunaVoiceInputBufferBytes = 3200;   // 100 ms PCM 16 kHz mono int16
static const UInt32 kLunaVoiceOutputBufferBytes = 4800;  // 100 ms PCM 24 kHz mono int16
static const NSUInteger kLunaVoiceOutputBufferCount = 4;
static const NSUInteger kLunaVoiceMaxReconnects = 2;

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

@interface LunaVoiceClient () <LunaVoiceSocketDelegate> {
    AudioQueueRef _inputQueue;
    AudioQueueBufferRef _inputBuffers[3];
    AudioQueueRef _outputQueue;
    AudioQueueBufferRef _outputBuffers[kLunaVoiceOutputBufferCount];
    BOOL _outputBufferBusy[kLunaVoiceOutputBufferCount];
    NSMutableData *_pendingOutput;
    BOOL _audioSessionActive;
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
@property (nonatomic, assign) BOOL speaking;
@property (nonatomic, assign) BOOL suppressInput;
@property (nonatomic, assign) BOOL turnCompletePending;

- (void)handleInputBuffer:(AudioQueueBufferRef)buffer queue:(AudioQueueRef)queue;
- (void)handleOutputBuffer:(AudioQueueBufferRef)buffer queue:(AudioQueueRef)queue;
- (void)invalidateTimers;
- (void)beginSpeakingIfNeeded;
- (BOOL)isPlaybackDrained;
- (void)checkPlaybackDrain;
- (void)playbackDrainTimerFired:(NSTimer *)timer;
- (void)inputGuardTimerFired:(NSTimer *)timer;

@end

static void LunaVoiceInputCallback(void *inUserData,
                                   AudioQueueRef inAQ,
                                   AudioQueueBufferRef inBuffer,
                                   const AudioTimeStamp *inStartTime,
                                   UInt32 inNumberPacketDescriptions,
                                   const AudioStreamPacketDescription *inPacketDescs) {
    LunaVoiceClient *client = (__bridge LunaVoiceClient *)inUserData;
    if (client != nil) {
        [client handleInputBuffer:inBuffer queue:inAQ];
    }
}

static void LunaVoiceOutputCallback(void *inUserData,
                                    AudioQueueRef inAQ,
                                    AudioQueueBufferRef inBuffer) {
    LunaVoiceClient *client = (__bridge LunaVoiceClient *)inUserData;
    if (client != nil) {
        [client handleOutputBuffer:inBuffer queue:inAQ];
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
    }
    return self;
}

- (BOOL)isActive {
    return !self.stopped;
}

- (void)dealloc {
    [self invalidateTimers];
    [self cleanupAudio];
    LunaVoiceSocket *oldSocket = self.socket;
    self.socket = nil;
    oldSocket.delegate = nil;
    [oldSocket close];
}

- (void)invalidateTimers {
    [self.reconnectTimer invalidate];
    self.reconnectTimer = nil;
    [self.playbackDrainTimer invalidate];
    self.playbackDrainTimer = nil;
    [self.inputGuardTimer invalidate];
    self.inputGuardTimer = nil;
}

#pragma mark - API publica

- (void)startWithBaseURL:(NSString *)baseURL {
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
    [self invalidateTimers];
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
            [strongSelf finishWithMessage:@"Permissão de microfone negada. Ative o microfone em Ajustes e tente novamente. O chat por texto continua funcionando."];
            return;
        }
        [strongSelf openSocket];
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
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *error = nil;
    if (![session setCategory:AVAudioSessionCategoryPlayAndRecord error:&error]) {
        if (errorMessage != NULL) {
            *errorMessage = @"Não foi possível configurar o áudio para o modo de voz neste aparelho.";
        }
        return NO;
    }
    if ([session respondsToSelector:@selector(overrideOutputAudioPort:error:)]) {
        [session overrideOutputAudioPort:AVAudioSessionPortOverrideSpeaker error:NULL];
    } else {
        UInt32 route = kAudioSessionOverrideAudioRoute_Speaker;
        AudioSessionSetProperty(kAudioSessionProperty_OverrideAudioRoute, sizeof(route), &route);
    }
    if (![session setActive:YES error:&error]) {
        if (errorMessage != NULL) {
            *errorMessage = @"Não foi possível ativar o áudio para o modo de voz neste aparelho.";
        }
        return NO;
    }
    _audioSessionActive = YES;
    return YES;
}

- (void)deactivateAudioSession {
    if (!_audioSessionActive) {
        return;
    }
    _audioSessionActive = NO;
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
    AudioStreamBasicDescription format;
    memset(&format, 0, sizeof(format));
    format.mSampleRate = 16000.0;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    format.mBytesPerPacket = 2;
    format.mFramesPerPacket = 1;
    format.mBytesPerFrame = 2;
    format.mChannelsPerFrame = 1;
    format.mBitsPerChannel = 16;

    OSStatus status = AudioQueueNewInput(&format,
                                         LunaVoiceInputCallback,
                                         (__bridge void *)self,
                                         CFRunLoopGetMain(),
                                         kCFRunLoopCommonModes,
                                         0,
                                         &_inputQueue);
    if (status != noErr || _inputQueue == NULL) {
        _inputQueue = NULL;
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
        if (errorMessage != NULL) {
            *errorMessage = @"Não foi possível iniciar o microfone. Feche outros aplicativos que estejam usando o áudio e tente novamente.";
        }
        return NO;
    }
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
    AudioStreamBasicDescription format;
    memset(&format, 0, sizeof(format));
    format.mSampleRate = 24000.0;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    format.mBytesPerPacket = 2;
    format.mFramesPerPacket = 1;
    format.mBytesPerFrame = 2;
    format.mChannelsPerFrame = 1;
    format.mBitsPerChannel = 16;

    OSStatus status = AudioQueueNewOutput(&format,
                                          LunaVoiceOutputCallback,
                                          (__bridge void *)self,
                                          CFRunLoopGetMain(),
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
    if (_outputQueue != NULL) {
        UInt32 running = 0;
        UInt32 runningSize = (UInt32)sizeof(running);
        if (AudioQueueGetProperty(_outputQueue, kAudioQueueProperty_IsRunning, &running, &runningSize) == noErr && running == 0) {
            AudioQueueStart(_outputQueue, NULL);
        }
    }
}

- (void)enqueuePlaybackData:(NSData *)pcm {
    if (self.stopped || pcm == nil || [pcm length] < 2) {
        return;
    }
    if (_outputQueue == NULL || _pendingOutput == nil) {
        return;
    }
    [_pendingOutput appendData:pcm];
    // Limita atraso maximo em cerca de 2 segundos de audio pendente.
    if ([_pendingOutput length] > 96000) {
        NSUInteger excess = [_pendingOutput length] - 96000;
        excess -= excess % 2;
        [_pendingOutput replaceBytesInRange:NSMakeRange(0, excess) withBytes:NULL length:0];
    }
    [self pumpOutputForce:NO];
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
    // Reforca o envio do ultimo trecho parcial (< 100 ms) sempre que um buffer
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
    [self.delegate voiceClientDidCompleteTurn:self];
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
    [socket connect];
}

- (void)startAudioSessionAfterReady {
    NSString *error = nil;
    if (![self activateAudioSessionWithError:&error]) {
        [self finishWithMessage:error];
        return;
    }
    if (![self createOutputQueueWithError:&error]) {
        [self finishWithMessage:error];
        return;
    }
    if (![self createInputQueueWithError:&error]) {
        [self finishWithMessage:error];
        return;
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
        [self.delegate voiceClientDidBecomeReady:self];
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
            [self.delegate voiceClient:self didReceiveInputTranscript:(NSString *)textValue];
        }
    } else if ([type isEqualToString:@"output_transcript"]) {
        id textValue = [message objectForKey:@"text"];
        if ([textValue isKindOfClass:[NSString class]] && [(NSString *)textValue length] > 0) {
            [self beginSpeakingIfNeeded];
            [self.delegate voiceClient:self didReceiveOutputTranscript:(NSString *)textValue];
        }
    } else if ([type isEqualToString:@"interrupted"]) {
        [self invalidateTimers];
        self.speaking = NO;
        self.suppressInput = NO;
        self.turnCompletePending = NO;
        [self stopPlayback];
        [self.delegate voiceClientDidInterrupt:self];
    } else if ([type isEqualToString:@"turn_complete"]) {
        [self pumpOutputForce:YES];
        if (self.speaking) {
            self.turnCompletePending = YES;
            [self checkPlaybackDrain];
        } else {
            [self.delegate voiceClientDidCompleteTurn:self];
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

- (void)notifyStatus:(NSString *)status {
    id<LunaVoiceClientDelegate> delegate = self.delegate;
    if (delegate != nil && [delegate respondsToSelector:@selector(voiceClient:didChangeStatus:)]) {
        [delegate voiceClient:self didChangeStatus:status];
    }
}

- (void)notifyStopWithMessage:(NSString *)message {
    id<LunaVoiceClientDelegate> delegate = self.delegate;
    if (delegate != nil && [delegate respondsToSelector:@selector(voiceClient:didStopWithMessage:)]) {
        [delegate voiceClient:self didStopWithMessage:message];
    }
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
    [self invalidateTimers];
    LunaVoiceSocket *socket = self.socket;
    self.socket = nil;
    if (socket != nil) {
        [socket sendJSONObject:[NSDictionary dictionaryWithObject:@"stop" forKey:@"type"]];
        socket.delegate = nil;
        [socket close];
    }
    [self cleanupAudio];
    [self notifyStopWithMessage:(message != nil ? message : @"Conversa de voz encerrada.")];
}

@end
