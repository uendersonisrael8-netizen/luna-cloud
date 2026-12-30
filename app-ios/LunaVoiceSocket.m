#import "LunaVoiceSocket.h"
#import <CFNetwork/CFNetwork.h>
#import <CoreFoundation/CoreFoundation.h>
#include <stdlib.h>
#include <string.h>

static NSString *LunaSocketBase64Encode(NSData *data) {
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

@interface LunaVoiceSocket () <NSStreamDelegate>

@property (nonatomic, copy) NSString *host;
@property (nonatomic, assign) NSUInteger port;
@property (nonatomic, assign) BOOL secure;
@property (nonatomic, copy) NSString *pathWithQuery;
@property (nonatomic, strong) NSInputStream *inputStream;
@property (nonatomic, strong) NSOutputStream *outputStream;
@property (nonatomic, strong) NSMutableData *receiveBuffer;
@property (nonatomic, strong) NSMutableData *sendBuffer;
@property (nonatomic, assign) BOOL inputOpened;
@property (nonatomic, assign) BOOL outputOpened;
@property (nonatomic, assign) BOOL handshakeSent;
@property (nonatomic, assign) BOOL handshakeDone;
@property (nonatomic, assign) BOOL webSocketOpen;
@property (nonatomic, assign) BOOL closed;
@property (nonatomic, assign) uint8_t fragmentOpcode;
@property (nonatomic, strong) NSMutableData *fragmentBuffer;
// Run loop onde os streams foram agendados (thread de voz), nunca a main.
@property (nonatomic, strong) NSRunLoop *streamsRunLoop;

@end

@implementation LunaVoiceSocket

- (id)initWithURLString:(NSString *)urlString {
    self = [super init];
    if (self) {
        NSURL *url = [NSURL URLWithString:urlString];
        NSString *scheme = [[url scheme] lowercaseString];
        NSString *host = [url host];
        if (url == nil || host == nil || [host length] == 0) {
            return nil;
        }
        self.host = host;
        self.secure = [scheme isEqualToString:@"wss"] || [scheme isEqualToString:@"https"];
        NSNumber *portNumber = [url port];
        if (portNumber != nil) {
            self.port = (NSUInteger)[portNumber unsignedIntegerValue];
        } else {
            self.port = self.secure ? 443 : 80;
        }
        NSString *path = [url path];
        if (path == nil || [path length] == 0) {
            path = @"/";
        }
        NSString *query = [url query];
        if (query != nil && [query length] > 0) {
            self.pathWithQuery = [path stringByAppendingFormat:@"?%@", query];
        } else {
            self.pathWithQuery = path;
        }
        _fragmentOpcode = 0;
    }
    return self;
}

- (BOOL)isOpen {
    return self.webSocketOpen && !self.closed;
}

- (void)resetConnectionState {
    self.receiveBuffer = [NSMutableData data];
    self.sendBuffer = [NSMutableData data];
    self.inputOpened = NO;
    self.outputOpened = NO;
    self.handshakeSent = NO;
    self.handshakeDone = NO;
    self.webSocketOpen = NO;
    self.closed = NO;
    self.fragmentOpcode = 0;
    self.fragmentBuffer = nil;
}

- (void)teardownStreams {
    NSInputStream *inStream = self.inputStream;
    NSOutputStream *outStream = self.outputStream;
    self.inputStream = nil;
    self.outputStream = nil;
    NSRunLoop *runLoop = self.streamsRunLoop;
    if (runLoop == nil) {
        runLoop = [NSRunLoop mainRunLoop];
    }
    if (inStream != nil) {
        inStream.delegate = nil;
        [inStream removeFromRunLoop:runLoop forMode:NSRunLoopCommonModes];
        [inStream close];
    }
    if (outStream != nil) {
        outStream.delegate = nil;
        [outStream removeFromRunLoop:runLoop forMode:NSRunLoopCommonModes];
        [outStream close];
    }
    self.inputOpened = NO;
    self.outputOpened = NO;
}

- (void)connect {
    [self teardownStreams];
    [self resetConnectionState];

    CFReadStreamRef readStream = NULL;
    CFWriteStreamRef writeStream = NULL;
    CFStreamCreatePairWithSocketToHost(kCFAllocatorDefault,
                                       (__bridge CFStringRef)self.host,
                                       (UInt32)self.port,
                                       &readStream,
                                       &writeStream);
    if (readStream == NULL || writeStream == NULL) {
        if (readStream != NULL) {
            CFRelease(readStream);
        }
        if (writeStream != NULL) {
            CFRelease(writeStream);
        }
        [self failWithErrorMessage:@"Não foi possível preparar a conexão de voz."];
        return;
    }
    if (self.secure) {
        NSDictionary *sslSettings = [NSDictionary dictionaryWithObjectsAndKeys:
            (id)kCFStreamSocketSecurityLevelNegotiatedSSL, (id)kCFStreamSSLLevel,
            self.host, (id)kCFStreamSSLPeerName,
            nil];
        CFReadStreamSetProperty(readStream, kCFStreamPropertySSLSettings, (__bridge CFDictionaryRef)sslSettings);
        CFWriteStreamSetProperty(writeStream, kCFStreamPropertySSLSettings, (__bridge CFDictionaryRef)sslSettings);
    }

    NSInputStream *inStream = (__bridge_transfer NSInputStream *)readStream;
    NSOutputStream *outStream = (__bridge_transfer NSOutputStream *)writeStream;
    self.inputStream = inStream;
    self.outputStream = outStream;
    // Agenda na run loop da thread de voz (current) para o handshake/TLS nao
    // rodarem na main thread.
    NSRunLoop *runLoop = [NSRunLoop currentRunLoop];
    self.streamsRunLoop = runLoop;
    [inStream setDelegate:self];
    [outStream setDelegate:self];
    [inStream scheduleInRunLoop:runLoop forMode:NSRunLoopCommonModes];
    [outStream scheduleInRunLoop:runLoop forMode:NSRunLoopCommonModes];
    [inStream open];
    [outStream open];
}

- (void)close {
    self.delegate = nil;
    self.closed = YES;
    self.webSocketOpen = NO;
    [self teardownStreams];
    self.receiveBuffer = nil;
    self.sendBuffer = nil;
    self.fragmentBuffer = nil;
}

- (void)failWithErrorMessage:(NSString *)message {
    if (self.closed) {
        return;
    }
    self.closed = YES;
    self.webSocketOpen = NO;
    id<LunaVoiceSocketDelegate> target = self.delegate;
    self.delegate = nil;
    [self teardownStreams];
    self.receiveBuffer = nil;
    self.sendBuffer = nil;
    self.fragmentBuffer = nil;
    if (target != nil && [target respondsToSelector:@selector(voiceSocket:didCloseWithError:)]) {
        [target voiceSocket:self didCloseWithError:(message != nil ? message : @"A conexão de voz foi encerrada.")];
    }
}

- (void)dealloc {
    self.delegate = nil;
    [self teardownStreams];
}

- (void)maybeSendHandshake {
    if (self.handshakeSent || self.closed) {
        return;
    }
    if (!self.inputOpened || !self.outputOpened) {
        return;
    }
    self.handshakeSent = YES;

    uint8_t randomBytes[16];
    for (int i = 0; i < 16; i++) {
        randomBytes[i] = (uint8_t)(arc4random() & 0xFF);
    }
    NSData *keyData = [NSData dataWithBytes:randomBytes length:16];
    NSString *key = LunaSocketBase64Encode(keyData);
    NSString *hostHeader = self.host;
    BOOL defaultPort = (self.secure && self.port == 443) || (!self.secure && self.port == 80);
    if (!defaultPort) {
        hostHeader = [NSString stringWithFormat:@"%@:%lu", self.host, (unsigned long)self.port];
    }
    NSString *request = [NSString stringWithFormat:
        @"GET %@ HTTP/1.1\r\nHost: %@\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %@\r\nSec-WebSocket-Version: 13\r\nUser-Agent: LunaIA/2.10\r\n\r\n",
        self.pathWithQuery, hostHeader, key];
    NSData *requestData = [request dataUsingEncoding:NSUTF8StringEncoding];
    if (requestData != nil) {
        [self.sendBuffer appendData:requestData];
        [self flushSendBuffer];
    }
}

- (void)flushSendBuffer {
    if (self.closed || !self.outputOpened || self.outputStream == nil || self.sendBuffer == nil) {
        return;
    }
    if ([self.sendBuffer length] == 0) {
        return;
    }
    NSOutputStream *stream = self.outputStream;
    NSUInteger guard = 0;
    while ([self.sendBuffer length] > 0 && [stream hasSpaceAvailable] && guard < 4096) {
        guard += 1;
        NSInteger written = [stream write:(const uint8_t *)[self.sendBuffer bytes]
                                maxLength:(NSUInteger)[self.sendBuffer length]];
        if (written <= 0) {
            break;
        }
        [self.sendBuffer replaceBytesInRange:NSMakeRange(0, (NSUInteger)written) withBytes:NULL length:0];
    }
    if ([self.sendBuffer length] > 2 * 1024 * 1024) {
        [self failWithErrorMessage:@"A conexão de voz ficou congestionada."];
    }
}

- (NSData *)frameWithOpcode:(uint8_t)opcode payload:(NSData *)payload {
    NSMutableData *frame = [NSMutableData data];
    uint8_t header[14];
    NSUInteger headerLength = 2;
    header[0] = (uint8_t)(0x80 | (opcode & 0x0F));
    NSUInteger length = (payload != nil) ? [payload length] : 0;
    if (length <= 125) {
        header[1] = (uint8_t)(0x80 | length);
    } else if (length <= 65535) {
        header[1] = (uint8_t)(0x80 | 126);
        header[2] = (uint8_t)((length >> 8) & 0xFF);
        header[3] = (uint8_t)(length & 0xFF);
        headerLength = 4;
    } else {
        header[1] = (uint8_t)(0x80 | 127);
        uint64_t bigLength = (uint64_t)length;
        for (int i = 0; i < 8; i++) {
            header[2 + i] = (uint8_t)((bigLength >> (56 - (8 * i))) & 0xFF);
        }
        headerLength = 10;
    }
    uint8_t mask[4];
    for (int i = 0; i < 4; i++) {
        mask[i] = (uint8_t)(arc4random() & 0xFF);
    }
    memcpy(header + headerLength, mask, 4);
    headerLength += 4;
    [frame appendBytes:header length:headerLength];

    if (length > 0) {
        NSMutableData *masked = [NSMutableData dataWithLength:length];
        const uint8_t *src = (const uint8_t *)[payload bytes];
        uint8_t *dst = (uint8_t *)[masked mutableBytes];
        for (NSUInteger i = 0; i < length; i++) {
            dst[i] = (uint8_t)(src[i] ^ mask[i % 4]);
        }
        [frame appendData:masked];
    }
    return frame;
}

- (void)sendJSONObject:(NSDictionary *)dictionary {
    if (self.closed || !self.webSocketOpen || dictionary == nil) {
        return;
    }
    NSError *error = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:dictionary options:0 error:&error];
    if (json == nil) {
        return;
    }
    NSData *frame = [self frameWithOpcode:0x1 payload:json];
    if (self.sendBuffer == nil) {
        self.sendBuffer = [NSMutableData data];
    }
    [self.sendBuffer appendData:frame];
    [self flushSendBuffer];
}

- (void)deliverTextPayload:(NSData *)payload {
    if (self.closed) {
        return;
    }
    id<LunaVoiceSocketDelegate> target = self.delegate;
    if (target != nil && [target respondsToSelector:@selector(voiceSocket:didReceiveMessageData:)]) {
        [target voiceSocket:self didReceiveMessageData:payload];
    }
}

- (void)handleFrameWithFin:(BOOL)fin opcode:(uint8_t)opcode payload:(NSData *)payload {
    if (self.closed) {
        return;
    }
    if (opcode == 0x8) {
        [self failWithErrorMessage:@"A conexão de voz foi encerrada."];
        return;
    }
    if (opcode == 0x9) {
        NSData *pong = [self frameWithOpcode:0xA payload:payload];
        [self.sendBuffer appendData:pong];
        [self flushSendBuffer];
        return;
    }
    if (opcode == 0xA) {
        return;
    }
    if (opcode == 0x1 || opcode == 0x2) {
        if (fin) {
            if (opcode == 0x1) {
                [self deliverTextPayload:payload];
            }
        } else {
            self.fragmentOpcode = opcode;
            self.fragmentBuffer = [NSMutableData dataWithData:payload];
        }
        return;
    }
    if (opcode == 0x0) {
        if (self.fragmentBuffer == nil) {
            return;
        }
        [self.fragmentBuffer appendData:payload];
        if (fin) {
            uint8_t originalOpcode = self.fragmentOpcode;
            NSData *complete = [NSData dataWithData:self.fragmentBuffer];
            self.fragmentBuffer = nil;
            self.fragmentOpcode = 0;
            if (originalOpcode == 0x1) {
                [self deliverTextPayload:complete];
            }
        }
    }
}

- (void)processFrames {
    if (self.closed || self.receiveBuffer == nil) {
        return;
    }
    const uint8_t *bytes = (const uint8_t *)[self.receiveBuffer bytes];
    NSUInteger total = [self.receiveBuffer length];
    NSUInteger offset = 0;
    while (total - offset >= 2 && !self.closed) {
        uint8_t b0 = bytes[offset];
        uint8_t b1 = bytes[offset + 1];
        BOOL fin = (b0 & 0x80) != 0;
        uint8_t opcode = (uint8_t)(b0 & 0x0F);
        BOOL masked = (b1 & 0x80) != 0;
        uint64_t payloadLength = (uint64_t)(b1 & 0x7F);
        NSUInteger cursor = offset + 2;
        if (payloadLength == 126) {
            if (total - cursor < 2) {
                break;
            }
            payloadLength = ((uint64_t)bytes[cursor] << 8) | (uint64_t)bytes[cursor + 1];
            cursor += 2;
        } else if (payloadLength == 127) {
            if (total - cursor < 8) {
                break;
            }
            payloadLength = 0;
            for (int i = 0; i < 8; i++) {
                payloadLength = (payloadLength << 8) | (uint64_t)bytes[cursor + i];
            }
            cursor += 8;
        }
        if (payloadLength > 4 * 1024 * 1024) {
            [self failWithErrorMessage:@"Mensagem de voz muito grande."];
            return;
        }
        uint8_t maskKey[4] = {0, 0, 0, 0};
        if (masked) {
            if (total - cursor < 4) {
                break;
            }
            memcpy(maskKey, bytes + cursor, 4);
            cursor += 4;
        }
        NSUInteger length = (NSUInteger)payloadLength;
        if (total - cursor < length) {
            break;
        }
        NSMutableData *payload = [NSMutableData dataWithBytes:(bytes + cursor) length:length];
        if (masked && length > 0) {
            uint8_t *payloadBytes = (uint8_t *)[payload mutableBytes];
            for (NSUInteger i = 0; i < length; i++) {
                payloadBytes[i] = (uint8_t)(payloadBytes[i] ^ maskKey[i % 4]);
            }
        }
        offset = cursor + length;
        [self handleFrameWithFin:fin opcode:opcode payload:payload];
    }
    if (!self.closed && offset > 0 && self.receiveBuffer != nil) {
        [self.receiveBuffer replaceBytesInRange:NSMakeRange(0, offset) withBytes:NULL length:0];
    }
}

- (NSInteger)findHeaderTerminatorInBuffer:(NSData *)data {
    // Busca manual por CRLF CRLF (NSData rangeOfData: e iOS 7+).
    const uint8_t *bytes = (const uint8_t *)[data bytes];
    NSUInteger length = [data length];
    if (length < 4) {
        return -1;
    }
    for (NSUInteger i = 0; i + 3 < length; i++) {
        if (bytes[i] == 0x0D && bytes[i + 1] == 0x0A && bytes[i + 2] == 0x0D && bytes[i + 3] == 0x0A) {
            return (NSInteger)i;
        }
    }
    return -1;
}

- (void)processHandshakeResponse {
    if (self.closed || self.receiveBuffer == nil) {
        return;
    }
    NSInteger terminatorIndex = [self findHeaderTerminatorInBuffer:self.receiveBuffer];
    if (terminatorIndex < 0) {
        if ([self.receiveBuffer length] > 16384) {
            [self failWithErrorMessage:@"Resposta inválida do servidor de voz."];
        }
        return;
    }
    NSUInteger headerEnd = (NSUInteger)terminatorIndex + 4;
    NSData *headerData = [self.receiveBuffer subdataWithRange:NSMakeRange(0, (NSUInteger)terminatorIndex)];
    [self.receiveBuffer replaceBytesInRange:NSMakeRange(0, headerEnd) withBytes:NULL length:0];
    NSString *header = [[NSString alloc] initWithData:headerData encoding:NSUTF8StringEncoding];
    NSString *lower = (header != nil) ? [header lowercaseString] : @"";
    NSArray *headerLines = [header componentsSeparatedByString:@"\r\n"];
    NSString *firstLine = ([headerLines count] > 0) ? [headerLines objectAtIndex:0] : @"";
    NSRange statusRange = [firstLine rangeOfString:@" 101"];
    if (statusRange.location == NSNotFound || [lower rangeOfString:@"upgrade: websocket"].location == NSNotFound) {
        [self failWithErrorMessage:@"O servidor de voz não aceitou a conexão."];
        return;
    }
    self.handshakeDone = YES;
    self.webSocketOpen = YES;
    id<LunaVoiceSocketDelegate> target = self.delegate;
    if (target != nil && [target respondsToSelector:@selector(voiceSocketDidOpen:)]) {
        [target voiceSocketDidOpen:self];
    }
    if (!self.closed && self.receiveBuffer != nil && [self.receiveBuffer length] > 0) {
        [self processFrames];
    }
}

- (void)readAvailableBytes {
    if (self.closed || self.inputStream == nil) {
        return;
    }
    uint8_t buffer[4096];
    while (!self.closed && [self.inputStream hasBytesAvailable]) {
        // @autoreleasepool no loop de leitura: cada pacote/JSON temporario e
        // liberado imediatamente, evitando acúmulo de RAM na thread de rede.
        @autoreleasepool {
        NSInteger readBytes = [self.inputStream read:buffer maxLength:sizeof(buffer)];
        if (readBytes <= 0) {
            break;
        }
        if (self.receiveBuffer == nil) {
            self.receiveBuffer = [NSMutableData data];
        }
        [self.receiveBuffer appendBytes:buffer length:(NSUInteger)readBytes];
        if (!self.handshakeDone) {
            [self processHandshakeResponse];
        } else {
            [self processFrames];
        }
        if (!self.closed && self.receiveBuffer != nil && [self.receiveBuffer length] > 4 * 1024 * 1024) {
            [self failWithErrorMessage:@"Resposta de voz muito grande."];
            return;
        }
        } // fim do @autoreleasepool do pacote
    }
}

- (void)stream:(NSStream *)aStream handleEvent:(NSStreamEvent)eventCode {
    if (self.closed) {
        return;
    }
    BOOL isInput = (aStream == self.inputStream);
    BOOL isOutput = (aStream == self.outputStream);
    if (!isInput && !isOutput) {
        return;
    }
    switch (eventCode) {
        case NSStreamEventOpenCompleted:
            if (isInput) {
                self.inputOpened = YES;
            } else if (isOutput) {
                self.outputOpened = YES;
            }
            [self maybeSendHandshake];
            break;
        case NSStreamEventHasSpaceAvailable:
            if (isOutput) {
                self.outputOpened = YES;
                [self maybeSendHandshake];
                [self flushSendBuffer];
            }
            break;
        case NSStreamEventHasBytesAvailable:
            if (isInput) {
                [self readAvailableBytes];
            }
            break;
        case NSStreamEventErrorOccurred: {
            NSError *streamError = [aStream streamError];
            NSString *message = nil;
            if (streamError != nil && [[streamError localizedDescription] length] > 0) {
                message = [streamError localizedDescription];
            } else {
                message = @"Falha na conexão de voz.";
            }
            [self failWithErrorMessage:message];
            break;
        }
        case NSStreamEventEndEncountered:
            [self failWithErrorMessage:@"A conexão de voz foi encerrada."];
            break;
        default:
            break;
    }
}

@end
