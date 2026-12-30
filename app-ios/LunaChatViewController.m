#import "LunaChatViewController.h"
#import "LunaVoiceClient.h"
#import <QuartzCore/QuartzCore.h>
#import <dispatch/dispatch.h>
#import <math.h>
#import <stdlib.h>

static NSString * const kLunaServerURLKey = @"LunaServerURL";
static NSString * const kLunaServerManualKey = @"LunaServerManual";
static NSString * const kLunaAutoServerURLsKey = @"LunaAutoServerURLs";
static NSString * const kLunaDefaultWorkerHTTPURL = @"http://luna-ipad.uendersonisrael11.workers.dev";
static NSString * const kLunaDefaultWorkerHTTPSURL = @"https://luna-ipad.uendersonisrael11.workers.dev";
static NSString * const kLunaDefaultRenderURL = @"https://luna-cloud-1sta.onrender.com";
static NSString * const kLunaMessageCellIdentifier = @"LunaMessageCell";
static NSString * const kLunaTypingCellIdentifier = @"LunaTypingCell";
static NSInteger const kLunaConfigAlertTag = 1001;
static NSUInteger const kLunaMaxMessageLength = 2000;
static NSUInteger const kLunaMaxMessages = 20; // mantem so as ultimas 20 na tela (RAM limitada)

static CGFloat const kLunaHeaderHeight = 52.0f;
static CGFloat const kLunaHeaderButtonSize = 44.0f;
static CGFloat const kLunaComposerHeight = 60.0f;
static CGFloat const kLunaPillHeight = 40.0f;
static CGFloat const kLunaSendSize = 32.0f;
static CGFloat const kLunaSideMargin = 16.0f;
static CGFloat const kLunaRowGutter = 8.0f;
static CGFloat const kLunaAvatarSize = 28.0f;
static CGFloat const kLunaAvatarGap = 10.0f;
static CGFloat const kLunaBubblePaddingH = 14.0f;
static CGFloat const kLunaBubblePaddingV = 10.0f;
static CGFloat const kLunaLunaTextOffsetY = 4.0f;
static CGFloat const kLunaNoticeGutter = 6.0f;
static CGFloat const kLunaTypingRowHeight = 44.0f;

static NSUInteger const kLunaMaxImageDimension = 512;
static CGFloat const kLunaImageJPEGQuality = 0.6f;
static CGFloat const kLunaThumbnailMaxDimension = 150.0f;
static CGFloat const kLunaAttachButtonSize = 32.0f;
static CGFloat const kLunaPreviewBarHeight = 56.0f;
// Maximo de imagens carregadas na RAM do chat ao mesmo tempo (iPad 1, 256 MB).
static NSUInteger const kLunaMaxImagesInMemory = 3;
// Modos de imagem acionados pelo botao "+".
typedef NS_ENUM(NSInteger, LunaImageMode) {
    LunaImageModeNone = 0,
    LunaImageModeCreate = 1,
    LunaImageModeEdit = 2
};
static CGFloat const kLunaPreviewThumbSize = 44.0f;
static CGFloat const kLunaImageTextGap = 6.0f;

static NSTimeInterval const kLunaPingTimeoutSeconds = 8.0;
static NSTimeInterval const kLunaReconnectInitialDelay = 3.0;
static NSTimeInterval const kLunaReconnectMaxDelay = 30.0;
static NSTimeInterval const kLunaHealthCheckInterval = 20.0;

static CGFloat const kLunaMicButtonSize = 40.0f;
static CGFloat const kLunaMicButtonGap = 8.0f;
static CGFloat const kLunaVoicePanelHeight = 68.0f;

typedef enum {
    LunaMessageRoleLuna = 0,
    LunaMessageRoleUser = 1,
    LunaMessageRoleNotice = 2
} LunaMessageRole;

typedef enum {
    LunaConnectionStateChecking = 0,
    LunaConnectionStateConnected = 1,
    LunaConnectionStateUnavailable = 2
} LunaConnectionState;

static UIColor *LunaColor(CGFloat r, CGFloat g, CGFloat b) {
    return [UIColor colorWithRed:(r / 255.0f) green:(g / 255.0f) blue:(b / 255.0f) alpha:1.0f];
}

static UIColor *LunaBackgroundColor(void) {
    static UIColor *color = nil;
    if (color == nil) color = LunaColor(33.0f, 33.0f, 33.0f);
    return color;
}

static UIColor *LunaSurfaceColor(void) {
    static UIColor *color = nil;
    if (color == nil) color = LunaColor(47.0f, 47.0f, 47.0f);
    return color;
}

static UIColor *LunaTextColor(void) {
    static UIColor *color = nil;
    if (color == nil) color = LunaColor(236.0f, 236.0f, 236.0f);
    return color;
}

static UIColor *LunaMutedTextColor(void) {
    static UIColor *color = nil;
    if (color == nil) color = LunaColor(154.0f, 154.0f, 154.0f);
    return color;
}

static UIColor *LunaAvatarBorderColor(void) {
    static UIColor *color = nil;
    if (color == nil) color = LunaColor(60.0f, 60.0f, 60.0f);
    return color;
}

static UIFont *LunaFontForRole(LunaMessageRole role) {
    if (role == LunaMessageRoleNotice) {
        return [UIFont systemFontOfSize:13.0f];
    }
    return [UIFont systemFontOfSize:17.0f];
}

static CGFloat LunaClampedWidth(CGFloat width) {
    if (width < 120.0f) {
        return 120.0f;
    }
    return width;
}

static CGFloat LunaUserBubbleMaxWidth(CGFloat width) {
    CGFloat maxBubble = floorf(width * 0.72f);
    CGFloat available = width - (2.0f * kLunaSideMargin);
    if (maxBubble > available) {
        maxBubble = available;
    }
    if (maxBubble < 80.0f) {
        maxBubble = 80.0f;
    }
    return maxBubble;
}

static CGSize LunaMessageTextSize(LunaMessageRole role, NSString *text, CGFloat width) {
    UIFont *font = LunaFontForRole(role);
    CGFloat safeWidth = LunaClampedWidth(width);
    CGFloat maxWidth = 40.0f;
    if (role == LunaMessageRoleUser) {
        maxWidth = LunaUserBubbleMaxWidth(safeWidth) - (2.0f * kLunaBubblePaddingH);
    } else if (role == LunaMessageRoleLuna) {
        maxWidth = safeWidth - kLunaSideMargin - kLunaAvatarSize - kLunaAvatarGap - kLunaSideMargin;
    } else {
        maxWidth = safeWidth - 48.0f;
    }
    if (maxWidth < 40.0f) {
        maxWidth = 40.0f;
    }
    NSString *safeText = (text != nil) ? text : @"";
    CGSize size = [safeText sizeWithFont:font
                      constrainedToSize:CGSizeMake(maxWidth, CGFLOAT_MAX)
                          lineBreakMode:NSLineBreakByWordWrapping];
    size.width = ceilf(size.width);
    size.height = ceilf(size.height);
    return size;
}

static CGSize LunaFittedImageSize(UIImage *image, CGFloat maxWidth) {
    if (image == nil) {
        return CGSizeZero;
    }
    CGSize size = image.size;
    if (size.width <= 0.0f || size.height <= 0.0f) {
        return CGSizeZero;
    }
    if (maxWidth > 0.0f && size.width > maxWidth) {
        CGFloat scale = maxWidth / size.width;
        size.width = maxWidth;
        size.height = floorf(size.height * scale);
        if (size.height < 1.0f) {
            size.height = 1.0f;
        }
    }
    return size;
}

static CGFloat LunaUserContentHeight(NSString *text, UIImage *thumbnail, CGFloat width, CGSize *outTextSize, CGSize *outThumbSize) {
    CGFloat safeWidth = LunaClampedWidth(width);
    CGFloat maxBubbleWidth = LunaUserBubbleMaxWidth(safeWidth);
    CGFloat maxInnerWidth = maxBubbleWidth - (2.0f * kLunaBubblePaddingH);
    if (maxInnerWidth < 20.0f) {
        maxInnerWidth = 20.0f;
    }
    CGSize textSize = CGSizeZero;
    if (text != nil && [text length] > 0) {
        textSize = LunaMessageTextSize(LunaMessageRoleUser, text, safeWidth);
    }
    CGSize thumbSize = LunaFittedImageSize(thumbnail, maxInnerWidth);
    CGFloat height = 0.0f;
    if (thumbSize.height > 0.0f) {
        height += thumbSize.height;
    }
    if (textSize.height > 0.0f) {
        if (height > 0.0f) {
            height += kLunaImageTextGap;
        }
        height += textSize.height;
    }
    if (outTextSize != NULL) {
        *outTextSize = textSize;
    }
    if (outThumbSize != NULL) {
        *outThumbSize = thumbSize;
    }
    return height;
}

static CGFloat LunaMessageRowHeight(LunaMessageRole role, NSString *text, UIImage *thumbnail, CGFloat width) {
    CGFloat safeWidth = LunaClampedWidth(width);
    if (role == LunaMessageRoleUser) {
        CGFloat contentHeight = LunaUserContentHeight(text, thumbnail, safeWidth, NULL, NULL);
        if (contentHeight < 20.0f) {
            contentHeight = 20.0f;
        }
        return contentHeight + (2.0f * kLunaBubblePaddingV) + (2.0f * kLunaRowGutter);
    }
    CGSize size = LunaMessageTextSize(role, text, safeWidth);
    if (role == LunaMessageRoleLuna) {
        CGFloat contentHeight = size.height + kLunaLunaTextOffsetY;
        if (contentHeight < kLunaAvatarSize) {
            contentHeight = kLunaAvatarSize;
        }
        return contentHeight + (2.0f * kLunaRowGutter);
    }
    return size.height + (2.0f * kLunaNoticeGutter);
}

static UIImage *LunaResizedImage(UIImage *image, CGFloat maxDimension) {
    if (image == nil) {
        return nil;
    }
    CGSize size = image.size;
    if (size.width <= 0.0f || size.height <= 0.0f) {
        return nil;
    }
    CGFloat maxSide = MAX(size.width, size.height);
    CGFloat scale = 1.0f;
    if (maxSide > maxDimension) {
        scale = maxDimension / maxSide;
    }
    CGFloat targetWidth = MAX(1.0f, floorf(size.width * scale));
    CGFloat targetHeight = MAX(1.0f, floorf(size.height * scale));
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(targetWidth, targetHeight), YES, 1.0f);
    [[UIColor whiteColor] setFill];
    UIRectFill(CGRectMake(0.0f, 0.0f, targetWidth, targetHeight));
    [image drawInRect:CGRectMake(0.0f, 0.0f, targetWidth, targetHeight)];
    UIImage *resized = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return resized;
}

static NSString *LunaBase64String(NSData *data) {
    if (data == nil || [data length] == 0) {
        return nil;
    }
    if ([data respondsToSelector:@selector(base64EncodedStringWithOptions:)]) {
        return [data base64EncodedStringWithOptions:0];
    }
    // iPad 1 roda no maximo iOS 5.1.1: codificador Base64 proprio, sem APIs do iOS 7.
    static const char table[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    NSUInteger length = [data length];
    NSUInteger outputLength = ((length + 2) / 3) * 4;
    char *output = (char *)malloc(outputLength);
    if (output == NULL) {
        return nil;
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
    NSString *encoded = [[NSString alloc] initWithBytes:output
                                                 length:outputLength
                                               encoding:NSASCIIStringEncoding];
    free(output);
    return encoded;
}

static UIImage *LunaMicrophoneIconImage(CGFloat size) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), NO, 0.0f);
    [[UIColor whiteColor] setFill];
    [[UIColor whiteColor] setStroke];
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextSetLineWidth(context, MAX(1.6f, size * 0.085f));
    CGContextSetLineCap(context, kCGLineCapRound);
    UIBezierPath *capsule = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(size * 0.37f, size * 0.15f, size * 0.26f, size * 0.44f)
                                                           cornerRadius:size * 0.13f];
    [capsule fill];
    UIBezierPath *arc = [UIBezierPath bezierPath];
    [arc addArcWithCenter:CGPointMake(size * 0.5f, size * 0.44f)
                   radius:size * 0.25f
               startAngle:0.0f
                 endAngle:(CGFloat)M_PI
                clockwise:YES];
    [arc stroke];
    UIBezierPath *stem = [UIBezierPath bezierPath];
    [stem moveToPoint:CGPointMake(size * 0.5f, size * 0.69f)];
    [stem addLineToPoint:CGPointMake(size * 0.5f, size * 0.83f)];
    [stem moveToPoint:CGPointMake(size * 0.35f, size * 0.85f)];
    [stem addLineToPoint:CGPointMake(size * 0.65f, size * 0.85f)];
    [stem stroke];
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return image;
}

static UIImage *LunaStopIconImage(CGFloat size) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), NO, 0.0f);
    [[UIColor whiteColor] setFill];
    UIBezierPath *square = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(size * 0.28f, size * 0.28f, size * 0.44f, size * 0.44f)
                                                          cornerRadius:3.0f];
    [square fill];
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return image;
}

#pragma mark - Modelo e celulas

@interface LunaMessage : NSObject
@property (nonatomic, assign) LunaMessageRole role;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, strong) UIImage *thumbnail;
+ (LunaMessage *)messageWithRole:(LunaMessageRole)role text:(NSString *)text;
+ (LunaMessage *)messageWithRole:(LunaMessageRole)role text:(NSString *)text thumbnail:(UIImage *)thumbnail;
@end

@implementation LunaMessage
+ (LunaMessage *)messageWithRole:(LunaMessageRole)role text:(NSString *)text {
    return [self messageWithRole:role text:text thumbnail:nil];
}
+ (LunaMessage *)messageWithRole:(LunaMessageRole)role text:(NSString *)text thumbnail:(UIImage *)thumbnail {
    LunaMessage *message = [[LunaMessage alloc] init];
    message.role = role;
    message.text = text;
    message.thumbnail = thumbnail;
    return message;
}
@end

@interface LunaMessageCell : UITableViewCell {
    UIView *_bubbleView;
    UIImageView *_imageView;
    UILabel *_messageLabel;
    UIView *_avatarView;
    UILabel *_avatarLabel;
    LunaMessageRole _messageRole;
    NSString *_messageText;
    UIImage *_messageThumbnail;
}
- (void)configureWithMessage:(LunaMessage *)message;
@end

@interface LunaTypingCell : UITableViewCell {
    UIView *_avatarView;
    UILabel *_avatarLabel;
    UILabel *_typingLabel;
    UIView *_dotView;
}
- (void)startPulsing;
- (void)setTypingText:(NSString *)text;
@end

#pragma mark - Celula de mensagem

@implementation LunaMessageCell

- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = LunaBackgroundColor();
        self.contentView.backgroundColor = LunaBackgroundColor();
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _bubbleView = [[UIView alloc] initWithFrame:CGRectZero];
        _bubbleView.backgroundColor = LunaSurfaceColor();
        _bubbleView.layer.cornerRadius = 16.0f;
        _bubbleView.userInteractionEnabled = NO;
        [self.contentView addSubview:_bubbleView];

        _imageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _imageView.backgroundColor = [UIColor clearColor];
        _imageView.contentMode = UIViewContentModeScaleAspectFill;
        _imageView.clipsToBounds = YES;
        _imageView.layer.cornerRadius = 10.0f;
        _imageView.hidden = YES;
        _imageView.userInteractionEnabled = NO;
        [self.contentView addSubview:_imageView];

        _messageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _messageLabel.backgroundColor = [UIColor clearColor];
        _messageLabel.opaque = NO;
        _messageLabel.numberOfLines = 0;
        _messageLabel.lineBreakMode = NSLineBreakByWordWrapping;
        [self.contentView addSubview:_messageLabel];

        _avatarView = [[UIView alloc] initWithFrame:CGRectZero];
        _avatarView.backgroundColor = LunaSurfaceColor();
        _avatarView.layer.cornerRadius = kLunaAvatarSize / 2.0f;
        _avatarView.layer.borderWidth = 1.0f;
        _avatarView.layer.borderColor = LunaAvatarBorderColor().CGColor;
        _avatarView.userInteractionEnabled = NO;
        [self.contentView addSubview:_avatarView];

        _avatarLabel = [[UILabel alloc] initWithFrame:CGRectMake(0.0f, 0.0f, kLunaAvatarSize, kLunaAvatarSize)];
        _avatarLabel.backgroundColor = [UIColor clearColor];
        _avatarLabel.text = @"✦";
        _avatarLabel.textColor = LunaTextColor();
        _avatarLabel.font = [UIFont boldSystemFontOfSize:14.0f];
        _avatarLabel.textAlignment = NSTextAlignmentCenter;
        [_avatarView addSubview:_avatarLabel];
    }
    return self;
}

- (void)configureWithMessage:(LunaMessage *)message {
    _messageRole = message.role;
    _messageText = [message.text copy];
    _messageThumbnail = message.thumbnail;
    _messageLabel.font = LunaFontForRole(_messageRole);
    _messageLabel.text = _messageText;
    _imageView.image = _messageThumbnail;

    if (_messageRole == LunaMessageRoleUser) {
        _messageLabel.textColor = LunaTextColor();
        _messageLabel.textAlignment = NSTextAlignmentLeft;
        _messageLabel.hidden = ([_messageText length] == 0);
        _bubbleView.hidden = NO;
        _imageView.hidden = (_messageThumbnail == nil);
        _avatarView.hidden = YES;
    } else if (_messageRole == LunaMessageRoleLuna) {
        _messageLabel.textColor = LunaTextColor();
        _messageLabel.textAlignment = NSTextAlignmentLeft;
        _messageLabel.hidden = NO;
        _bubbleView.hidden = YES;
        _imageView.hidden = YES;
        _avatarView.hidden = NO;
    } else {
        _messageLabel.textColor = LunaMutedTextColor();
        _messageLabel.textAlignment = NSTextAlignmentCenter;
        _messageLabel.hidden = NO;
        _bubbleView.hidden = YES;
        _imageView.hidden = YES;
        _avatarView.hidden = YES;
    }
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    if (width <= 0.0f) {
        return;
    }

    if (_messageRole == LunaMessageRoleUser) {
        CGSize textSize = CGSizeZero;
        CGSize thumbSize = CGSizeZero;
        CGFloat contentHeight = LunaUserContentHeight(_messageText, _messageThumbnail, width, &textSize, &thumbSize);
        if (contentHeight < 20.0f) {
            contentHeight = 20.0f;
        }
        CGFloat maxBubbleWidth = LunaUserBubbleMaxWidth(width);
        CGFloat innerWidth = MAX(textSize.width, thumbSize.width);
        CGFloat bubbleWidth = innerWidth + (2.0f * kLunaBubblePaddingH);
        if (bubbleWidth > maxBubbleWidth) {
            bubbleWidth = maxBubbleWidth;
        }
        CGFloat bubbleHeight = contentHeight + (2.0f * kLunaBubblePaddingV);
        CGFloat bubbleX = width - kLunaSideMargin - bubbleWidth;
        if (bubbleX < kLunaSideMargin) {
            bubbleX = kLunaSideMargin;
        }
        bubbleX = floorf(bubbleX);
        _bubbleView.frame = CGRectMake(bubbleX, kLunaRowGutter, bubbleWidth, bubbleHeight);

        CGFloat contentX = bubbleX + kLunaBubblePaddingH;
        CGFloat contentY = kLunaRowGutter + kLunaBubblePaddingV;
        if (_messageThumbnail != nil && thumbSize.height > 0.0f) {
            _imageView.hidden = NO;
            _imageView.frame = CGRectMake(contentX, contentY, thumbSize.width, thumbSize.height);
            contentY += thumbSize.height;
            if (textSize.height > 0.0f) {
                contentY += kLunaImageTextGap;
            }
        } else {
            _imageView.hidden = YES;
            _imageView.frame = CGRectZero;
        }
        if ([_messageText length] > 0) {
            _messageLabel.hidden = NO;
            _messageLabel.frame = CGRectMake(contentX,
                                             contentY,
                                             bubbleWidth - (2.0f * kLunaBubblePaddingH),
                                             textSize.height);
        } else {
            _messageLabel.hidden = YES;
            _messageLabel.frame = CGRectZero;
        }
        return;
    }

    _imageView.hidden = YES;
    _imageView.frame = CGRectZero;
    CGSize textSize = LunaMessageTextSize(_messageRole, _messageText, width);

    if (_messageRole == LunaMessageRoleLuna) {
        _avatarView.frame = CGRectMake(kLunaSideMargin, kLunaRowGutter, kLunaAvatarSize, kLunaAvatarSize);
        _avatarLabel.frame = CGRectMake(0.0f, 0.0f, kLunaAvatarSize, kLunaAvatarSize);
        CGFloat labelX = kLunaSideMargin + kLunaAvatarSize + kLunaAvatarGap;
        CGFloat labelWidth = width - labelX - kLunaSideMargin;
        if (labelWidth < 40.0f) {
            labelWidth = 40.0f;
        }
        _messageLabel.frame = CGRectMake(labelX,
                                         kLunaRowGutter + kLunaLunaTextOffsetY,
                                         labelWidth,
                                         textSize.height);
    } else {
        CGFloat labelX = 24.0f;
        CGFloat labelWidth = width - 48.0f;
        if (labelWidth < 40.0f) {
            labelWidth = 40.0f;
        }
        _messageLabel.frame = CGRectMake(labelX, kLunaNoticeGutter, labelWidth, textSize.height);
    }
}

@end

#pragma mark - Celula de digitacao

@implementation LunaTypingCell

- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = LunaBackgroundColor();
        self.contentView.backgroundColor = LunaBackgroundColor();
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _avatarView = [[UIView alloc] initWithFrame:CGRectZero];
        _avatarView.backgroundColor = LunaSurfaceColor();
        _avatarView.layer.cornerRadius = kLunaAvatarSize / 2.0f;
        _avatarView.layer.borderWidth = 1.0f;
        _avatarView.layer.borderColor = LunaAvatarBorderColor().CGColor;
        _avatarView.userInteractionEnabled = NO;
        [self.contentView addSubview:_avatarView];

        _avatarLabel = [[UILabel alloc] initWithFrame:CGRectMake(0.0f, 0.0f, kLunaAvatarSize, kLunaAvatarSize)];
        _avatarLabel.backgroundColor = [UIColor clearColor];
        _avatarLabel.text = @"✦";
        _avatarLabel.textColor = LunaTextColor();
        _avatarLabel.font = [UIFont boldSystemFontOfSize:14.0f];
        _avatarLabel.textAlignment = NSTextAlignmentCenter;
        [_avatarView addSubview:_avatarLabel];

        _typingLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _typingLabel.backgroundColor = [UIColor clearColor];
        _typingLabel.text = @"Luna está digitando...";
        _typingLabel.textColor = LunaMutedTextColor();
        _typingLabel.font = [UIFont systemFontOfSize:15.0f];
        _typingLabel.textAlignment = NSTextAlignmentLeft;
        _typingLabel.adjustsFontSizeToFitWidth = YES;
        if ([_typingLabel respondsToSelector:@selector(setMinimumScaleFactor:)]) {
            _typingLabel.minimumScaleFactor = 0.8f;
        }
        [self.contentView addSubview:_typingLabel];

        _dotView = [[UIView alloc] initWithFrame:CGRectZero];
        _dotView.backgroundColor = LunaTextColor();
        _dotView.layer.cornerRadius = 4.0f;
        _dotView.userInteractionEnabled = NO;
        [self.contentView addSubview:_dotView];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    if (width <= 0.0f) {
        return;
    }
    _avatarView.frame = CGRectMake(kLunaSideMargin, kLunaRowGutter, kLunaAvatarSize, kLunaAvatarSize);
    _avatarLabel.frame = CGRectMake(0.0f, 0.0f, kLunaAvatarSize, kLunaAvatarSize);

    CGFloat labelX = kLunaSideMargin + kLunaAvatarSize + kLunaAvatarGap;
    CGSize textSize = [_typingLabel.text sizeWithFont:_typingLabel.font];
    CGFloat labelWidth = ceilf(textSize.width);
    CGFloat maxLabelWidth = width - labelX - kLunaSideMargin - 16.0f;
    if (labelWidth > maxLabelWidth) {
        labelWidth = maxLabelWidth;
    }
    if (labelWidth < 40.0f) {
        labelWidth = 40.0f;
    }
    _typingLabel.frame = CGRectMake(labelX, kLunaRowGutter, labelWidth, kLunaAvatarSize);

    CGFloat dotX = labelX + labelWidth + 7.0f;
    CGFloat dotY = kLunaRowGutter + ((kLunaAvatarSize - 8.0f) / 2.0f);
    _dotView.frame = CGRectMake(dotX, dotY, 8.0f, 8.0f);
}

- (void)setTypingText:(NSString *)text {
    NSString *safeText = (text != nil && [text length] > 0) ? text : @"Luna está digitando...";
    _typingLabel.text = safeText;
    [self setNeedsLayout];
}

- (void)startPulsing {
    CALayer *dotLayer = _dotView.layer;
    [dotLayer removeAnimationForKey:@"luna.typing.pulse"];
    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = [NSNumber numberWithFloat:0.25f];
    pulse.toValue = [NSNumber numberWithFloat:1.0f];
    pulse.duration = 0.65;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [dotLayer addAnimation:pulse forKey:@"luna.typing.pulse"];
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [_dotView.layer removeAnimationForKey:@"luna.typing.pulse"];
}

@end

#pragma mark - Controlador

@interface LunaChatViewController () <UITextFieldDelegate, UIAlertViewDelegate, NSURLConnectionDataDelegate, UITableViewDataSource, UITableViewDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate, UIPopoverControllerDelegate, UIActionSheetDelegate, LunaVoiceClientDelegate>

@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) UIButton *composeButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *connectionLabel;
@property (nonatomic, strong) UIButton *configButton;
@property (nonatomic, strong) UIView *headerSeparator;

@property (nonatomic, strong) UITableView *tableView;

@property (nonatomic, strong) UIView *composerView;
@property (nonatomic, strong) UIView *composerSeparator;
@property (nonatomic, strong) UIView *inputPillView;
@property (nonatomic, strong) UITextField *inputField;
@property (nonatomic, strong) UIButton *attachButton;
@property (nonatomic, strong) UIButton *sendButton;

@property (nonatomic, strong) UIView *attachmentBarView;
@property (nonatomic, strong) UIImageView *attachmentThumbView;
@property (nonatomic, strong) UILabel *attachmentLabel;
@property (nonatomic, strong) UIButton *removeAttachmentButton;
@property (nonatomic, strong) NSData *pendingImageData;
@property (nonatomic, strong) UIImage *pendingImageThumbnail;
@property (nonatomic, strong) UIPopoverController *imagePopover;
@property (nonatomic, assign) NSInteger lunaImageMode;
@property (nonatomic, assign) BOOL imageResponsePending;
@property (nonatomic, strong) UIImage *pendingSaveThumbnail;

@property (nonatomic, strong) NSMutableArray *messages;
@property (nonatomic, strong) NSURLConnection *connection;
@property (nonatomic, strong) NSMutableData *responseData;
@property (nonatomic, assign) NSInteger responseStatusCode;
@property (nonatomic, assign) BOOL sending;
@property (nonatomic, assign) CGFloat keyboardOverlap;
@property (nonatomic, assign) CGFloat lastLayoutWidth;
@property (nonatomic, copy) NSString *pendingConfigText;
@property (nonatomic, copy) NSString *typingStatusText;

@property (nonatomic, assign) LunaConnectionState connectionState;
@property (nonatomic, copy) NSString *activeServerBaseURL;
@property (nonatomic, assign) NSUInteger connectionGeneration;
@property (nonatomic, assign) BOOL healthCheckInFlight;
@property (nonatomic, strong) NSTimer *reconnectTimer;
@property (nonatomic, strong) NSTimer *healthTimer;
@property (nonatomic, assign) NSTimeInterval reconnectDelay;
@property (nonatomic, assign) BOOL unavailableNoticeShown;

@property (nonatomic, strong) UIButton *microphoneButton;
@property (nonatomic, strong) UIView *voicePanelView;
@property (nonatomic, strong) UILabel *voiceTranscriptLabel;
@property (nonatomic, strong) UIButton *voiceEndButton;
@property (nonatomic, strong) UIActivityIndicatorView *voiceSpinner;
@property (nonatomic, assign) BOOL voiceReady;
@property (nonatomic, strong) LunaVoiceClient *voiceClient;
@property (nonatomic, assign) BOOL voiceActive;
@property (nonatomic, copy) NSString *voiceStatusText;
@property (nonatomic, copy) NSString *voiceUserText;
@property (nonatomic, copy) NSString *voiceLunaText;
@property (nonatomic, strong) NSMutableArray *voiceHistory;

@end

@implementation LunaChatViewController

#pragma mark - Ciclo de vida

- (void)viewDidLoad {
    [super viewDidLoad];

    if ([self respondsToSelector:@selector(setEdgesForExtendedLayout:)]) {
        self.edgesForExtendedLayout = UIRectEdgeNone;
    }
    if ([self respondsToSelector:@selector(setAutomaticallyAdjustsScrollViewInsets:)]) {
        self.automaticallyAdjustsScrollViewInsets = NO;
    }

    self.view.backgroundColor = LunaBackgroundColor();
    self.connectionState = LunaConnectionStateChecking;
    self.reconnectDelay = kLunaReconnectInitialDelay;
    self.voiceHistory = [NSMutableArray array];
    self.messages = [NSMutableArray arrayWithCapacity:32];
    [self.messages addObject:[LunaMessage messageWithRole:LunaMessageRoleLuna
                                                     text:@"Olá! Eu sou a Luna. Como posso ajudar você hoje?"]];

    // Cabecalho estilo ChatGPT
    self.headerView = [[UIView alloc] initWithFrame:CGRectZero];
    self.headerView.backgroundColor = LunaBackgroundColor();
    [self.view addSubview:self.headerView];

    self.composeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.composeButton.backgroundColor = [UIColor clearColor];
    self.composeButton.titleLabel.font = [UIFont systemFontOfSize:30.0f];
    [self.composeButton setTitle:@"+" forState:UIControlStateNormal];
    [self.composeButton setTitleColor:LunaTextColor() forState:UIControlStateNormal];
    [self.composeButton setTitleColor:LunaMutedTextColor() forState:UIControlStateHighlighted];
    self.composeButton.accessibilityLabel = @"Novo chat";
    [self.composeButton addTarget:self action:@selector(composeButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.composeButton];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.backgroundColor = [UIColor clearColor];
    self.titleLabel.text = @"Luna IA";
    self.titleLabel.textColor = LunaTextColor();
    self.titleLabel.font = [UIFont boldSystemFontOfSize:17.0f];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.headerView addSubview:self.titleLabel];

    self.connectionLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.connectionLabel.backgroundColor = [UIColor clearColor];
    self.connectionLabel.text = @"Conectando...";
    self.connectionLabel.textColor = LunaMutedTextColor();
    self.connectionLabel.font = [UIFont systemFontOfSize:11.5f];
    self.connectionLabel.textAlignment = NSTextAlignmentCenter;
    self.connectionLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.headerView addSubview:self.connectionLabel];

    self.configButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.configButton.backgroundColor = [UIColor clearColor];
    self.configButton.titleLabel.font = [UIFont systemFontOfSize:23.0f];
    [self.configButton setTitle:@"⚙" forState:UIControlStateNormal];
    [self.configButton setTitleColor:LunaTextColor() forState:UIControlStateNormal];
    [self.configButton setTitleColor:LunaMutedTextColor() forState:UIControlStateHighlighted];
    self.configButton.accessibilityLabel = @"Configurar servidor";
    [self.configButton addTarget:self action:@selector(configButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.configButton];

    self.headerSeparator = [[UIView alloc] initWithFrame:CGRectZero];
    self.headerSeparator.backgroundColor = LunaSurfaceColor();
    [self.headerView addSubview:self.headerSeparator];

    // Area de conversa
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.backgroundColor = LunaBackgroundColor();
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.allowsSelection = NO;
    self.tableView.alwaysBounceVertical = YES;
    self.tableView.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    self.tableView.contentInset = UIEdgeInsetsMake(6.0f, 0.0f, 6.0f, 0.0f);
    if ([self.tableView respondsToSelector:@selector(setKeyboardDismissMode:)]) {
        self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    }
    [self.view addSubview:self.tableView];

    // Barra inferior com campo em pilula
    self.composerView = [[UIView alloc] initWithFrame:CGRectZero];
    self.composerView.backgroundColor = LunaBackgroundColor();
    [self.view addSubview:self.composerView];

    self.composerSeparator = [[UIView alloc] initWithFrame:CGRectZero];
    self.composerSeparator.backgroundColor = LunaSurfaceColor();
    [self.composerView addSubview:self.composerSeparator];

    self.inputPillView = [[UIView alloc] initWithFrame:CGRectZero];
    self.inputPillView.backgroundColor = LunaSurfaceColor();
    self.inputPillView.layer.cornerRadius = kLunaPillHeight / 2.0f;
    [self.composerView addSubview:self.inputPillView];

    self.inputField = [[UITextField alloc] initWithFrame:CGRectZero];
    self.inputField.backgroundColor = [UIColor clearColor];
    self.inputField.textColor = LunaTextColor();
    self.inputField.font = [UIFont systemFontOfSize:17.0f];
    self.inputField.placeholder = @"Mensagem para a Luna...";
    self.inputField.borderStyle = UITextBorderStyleNone;
    self.inputField.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
    self.inputField.returnKeyType = UIReturnKeySend;
    self.inputField.enablesReturnKeyAutomatically = YES;
    self.inputField.autocapitalizationType = UITextAutocapitalizationTypeSentences;
    self.inputField.autocorrectionType = UITextAutocorrectionTypeYes;
    self.inputField.delegate = self;
    if ([[[UIDevice currentDevice] systemVersion] floatValue] >= 7.0f) {
        self.inputField.keyboardAppearance = UIKeyboardAppearanceDark;
    }
    if ([self.inputField respondsToSelector:@selector(setTintColor:)]) {
        self.inputField.tintColor = LunaTextColor();
    }
    UIView *leftPadding = [[UIView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 6.0f, kLunaPillHeight)];
    self.inputField.leftView = leftPadding;
    self.inputField.leftViewMode = UITextFieldViewModeAlways;
    UIView *rightPadding = [[UIView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 8.0f, kLunaPillHeight)];
    self.inputField.rightView = rightPadding;
    self.inputField.rightViewMode = UITextFieldViewModeAlways;
    [self.inputField addTarget:self action:@selector(inputTextChanged) forControlEvents:UIControlEventEditingChanged];
    [self.inputPillView addSubview:self.inputField];

    self.attachButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.attachButton.backgroundColor = [UIColor clearColor];
    self.attachButton.titleLabel.font = [UIFont systemFontOfSize:22.0f];
    [self.attachButton setTitle:@"+" forState:UIControlStateNormal];
    [self.attachButton setTitleColor:LunaTextColor() forState:UIControlStateNormal];
    [self.attachButton setTitleColor:LunaMutedTextColor() forState:UIControlStateHighlighted];
    self.attachButton.accessibilityLabel = @"Criar ou editar imagem";
    [self.attachButton addTarget:self action:@selector(plusButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.inputPillView addSubview:self.attachButton];

    self.sendButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.sendButton.backgroundColor = [UIColor whiteColor];
    self.sendButton.layer.cornerRadius = kLunaSendSize / 2.0f;
    self.sendButton.titleLabel.font = [UIFont boldSystemFontOfSize:20.0f];
    [self.sendButton setTitle:@"↑" forState:UIControlStateNormal];
    [self.sendButton setTitleColor:LunaColor(25.0f, 25.0f, 25.0f) forState:UIControlStateNormal];
    [self.sendButton setTitleColor:LunaColor(90.0f, 90.0f, 90.0f) forState:UIControlStateHighlighted];
    self.sendButton.accessibilityLabel = @"Enviar mensagem";
    [self.sendButton addTarget:self action:@selector(sendButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.inputPillView addSubview:self.sendButton];

    // Botao preto circular com microfone ao lado do campo (modo de voz)
    self.microphoneButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.microphoneButton.backgroundColor = [UIColor blackColor];
    self.microphoneButton.layer.cornerRadius = kLunaMicButtonSize / 2.0f;
    self.microphoneButton.layer.borderWidth = 1.0f;
    self.microphoneButton.layer.borderColor = [[UIColor blackColor] CGColor];
    [self.microphoneButton setImage:LunaMicrophoneIconImage(20.0f) forState:UIControlStateNormal];
    self.microphoneButton.accessibilityLabel = @"Conversar por voz";
    [self.microphoneButton addTarget:self action:@selector(microphoneButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.composerView addSubview:self.microphoneButton];

    // Painel de voz (transcricao em tempo real e botao de encerrar)
    self.voicePanelView = [[UIView alloc] initWithFrame:CGRectZero];
    self.voicePanelView.backgroundColor = LunaColor(26.0f, 26.0f, 26.0f);
    self.voicePanelView.hidden = YES;
    [self.view addSubview:self.voicePanelView];

    self.voiceTranscriptLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.voiceTranscriptLabel.backgroundColor = [UIColor clearColor];
    self.voiceTranscriptLabel.textColor = LunaTextColor();
    self.voiceTranscriptLabel.font = [UIFont systemFontOfSize:13.0f];
    self.voiceTranscriptLabel.numberOfLines = 3;
    self.voiceTranscriptLabel.lineBreakMode = NSLineBreakByTruncatingHead;
    [self.voicePanelView addSubview:self.voiceTranscriptLabel];

    // Indicador leve de carregamento (so na main thread) durante a conexao.
    self.voiceSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite];
    self.voiceSpinner.hidesWhenStopped = YES;
    [self.voicePanelView addSubview:self.voiceSpinner];

    self.voiceEndButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.voiceEndButton.backgroundColor = LunaColor(143.0f, 47.0f, 47.0f);
    self.voiceEndButton.layer.cornerRadius = 6.0f;
    self.voiceEndButton.titleLabel.font = [UIFont boldSystemFontOfSize:12.5f];
    [self.voiceEndButton setTitle:@"Encerrar" forState:UIControlStateNormal];
    [self.voiceEndButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [self.voiceEndButton setTitleColor:LunaMutedTextColor() forState:UIControlStateHighlighted];
    self.voiceEndButton.accessibilityLabel = @"Encerrar conversa de voz";
    [self.voiceEndButton addTarget:self action:@selector(endVoiceButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.voicePanelView addSubview:self.voiceEndButton];

    // Barra de previa da imagem anexada (acima do composer)
    self.attachmentBarView = [[UIView alloc] initWithFrame:CGRectZero];
    self.attachmentBarView.backgroundColor = LunaBackgroundColor();
    self.attachmentBarView.hidden = YES;
    [self.view addSubview:self.attachmentBarView];

    self.attachmentThumbView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.attachmentThumbView.backgroundColor = LunaSurfaceColor();
    self.attachmentThumbView.contentMode = UIViewContentModeScaleAspectFill;
    self.attachmentThumbView.clipsToBounds = YES;
    self.attachmentThumbView.layer.cornerRadius = 8.0f;
    [self.attachmentBarView addSubview:self.attachmentThumbView];

    self.attachmentLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.attachmentLabel.backgroundColor = [UIColor clearColor];
    self.attachmentLabel.text = @"Imagem anexada";
    self.attachmentLabel.textColor = LunaMutedTextColor();
    self.attachmentLabel.font = [UIFont systemFontOfSize:14.0f];
    [self.attachmentBarView addSubview:self.attachmentLabel];

    self.removeAttachmentButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.removeAttachmentButton.backgroundColor = LunaSurfaceColor();
    self.removeAttachmentButton.layer.cornerRadius = 14.0f;
    self.removeAttachmentButton.titleLabel.font = [UIFont boldSystemFontOfSize:16.0f];
    [self.removeAttachmentButton setTitle:@"×" forState:UIControlStateNormal];
    [self.removeAttachmentButton setTitleColor:LunaTextColor() forState:UIControlStateNormal];
    [self.removeAttachmentButton setTitleColor:LunaMutedTextColor() forState:UIControlStateHighlighted];
    self.removeAttachmentButton.accessibilityLabel = @"Remover imagem";
    [self.removeAttachmentButton addTarget:self action:@selector(removeAttachmentButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.attachmentBarView addSubview:self.removeAttachmentButton];

    [self updateSendButtonState];
    [self layoutInterface];
    self.lastLayoutWidth = self.view.bounds.size.width;
    [self.tableView reloadData];

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(keyboardWillChangeFrame:) name:UIKeyboardWillShowNotification object:nil];
    [center addObserver:self selector:@selector(keyboardWillChangeFrame:) name:UIKeyboardWillChangeFrameNotification object:nil];
    [center addObserver:self selector:@selector(keyboardWillHide:) name:UIKeyboardWillHideNotification object:nil];
    [center addObserver:self selector:@selector(applicationWillEnterForeground:) name:UIApplicationWillEnterForegroundNotification object:nil];
    [center addObserver:self selector:@selector(applicationDidEnterBackground:) name:UIApplicationDidEnterBackgroundNotification object:nil];

    [self startHealthTimer];
    [self startAutomaticConnectionWithCheckingState:YES];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    self.voiceClient.delegate = nil;
    [self.voiceClient stop];
    self.voiceClient = nil;
    NSURLConnection *activeConnection = self.connection;
    self.connection = nil;
    [activeConnection cancel];
    self.imagePopover.delegate = nil;
    self.imagePopover = nil;
    [self.reconnectTimer invalidate];
    self.reconnectTimer = nil;
    [self.healthTimer invalidate];
    self.healthTimer = nil;
    self.connectionGeneration = self.connectionGeneration + 1;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self scrollToBottomAnimated:NO];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutInterface];
    CGFloat width = self.view.bounds.size.width;
    if (fabsf(width - self.lastLayoutWidth) > 0.5f) {
        self.lastLayoutWidth = width;
        [self.tableView reloadData];
    }
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)interfaceOrientation {
    return YES;
}

- (NSUInteger)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAll;
}

- (void)didRotateFromInterfaceOrientation:(UIInterfaceOrientation)fromInterfaceOrientation {
    [super didRotateFromInterfaceOrientation:fromInterfaceOrientation];
    [self scrollToBottomAnimated:NO];
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    // iOS 7 avisou RAM baixa: libera caches/imagens/buffers nao essenciais para
    // evitar o Jetsam no iPad 1 (256 MB).
    @autoreleasepool {
        self.imagePopover = nil;
        if (self.pendingImageData != nil) {
            self.pendingImageData = nil;
        }
        self.pendingImageThumbnail = nil;
        // Mantem no maximo as ultimas mensagens na tela.
        while ([self.messages count] > kLunaMaxMessages) {
            [self.messages removeObjectAtIndex:0];
        }
        [self.tableView reloadData];
    }
}

#pragma mark - Layout e teclado

- (void)layoutInterface {
    CGRect bounds = self.view.bounds;
    CGFloat width = bounds.size.width;
    CGFloat height = bounds.size.height;

    self.headerView.frame = CGRectMake(0.0f, 0.0f, width, kLunaHeaderHeight);
    self.headerSeparator.frame = CGRectMake(0.0f, kLunaHeaderHeight - 1.0f, width, 1.0f);
    CGFloat headerButtonY = floorf((kLunaHeaderHeight - kLunaHeaderButtonSize) / 2.0f);
    self.composeButton.frame = CGRectMake(6.0f, headerButtonY, kLunaHeaderButtonSize, kLunaHeaderButtonSize);
    self.configButton.frame = CGRectMake(width - 6.0f - kLunaHeaderButtonSize,
                                         headerButtonY,
                                         kLunaHeaderButtonSize,
                                         kLunaHeaderButtonSize);
    CGFloat titleWidth = width - 120.0f;
    if (titleWidth < 80.0f) {
        titleWidth = 80.0f;
    }
    self.titleLabel.frame = CGRectMake(60.0f, 5.0f, titleWidth, 22.0f);
    self.connectionLabel.frame = CGRectMake(60.0f, 26.0f, titleWidth, 17.0f);

    CGFloat composerBottom = height - self.keyboardOverlap;
    BOOL modoImagemAtivo = (self.lunaImageMode != LunaImageModeNone);
    CGFloat previewHeight = (self.pendingImageData != nil || modoImagemAtivo) ? kLunaPreviewBarHeight : 0.0f;
    CGFloat voicePanelHeight = self.voiceActive ? kLunaVoicePanelHeight : 0.0f;
    CGFloat composerY = composerBottom - kLunaComposerHeight;
    self.composerView.frame = CGRectMake(0.0f, composerY, width, kLunaComposerHeight);
    self.composerSeparator.frame = CGRectMake(0.0f, 0.0f, width, 1.0f);

    CGFloat previewY = composerY - previewHeight;
    self.attachmentBarView.frame = CGRectMake(0.0f, previewY, width, previewHeight);
    self.attachmentBarView.hidden = (previewHeight <= 0.0f);
    if (previewHeight > 0.0f) {
        CGFloat thumbY = floorf((kLunaPreviewBarHeight - kLunaPreviewThumbSize) / 2.0f);
        self.attachmentThumbView.frame = CGRectMake(kLunaSideMargin,
                                                    thumbY,
                                                    kLunaPreviewThumbSize,
                                                    kLunaPreviewThumbSize);
        CGFloat labelX = kLunaSideMargin + kLunaPreviewThumbSize + 10.0f;
        CGFloat labelWidth = width - labelX - kLunaSideMargin - 36.0f;
        if (labelWidth < 40.0f) {
            labelWidth = 40.0f;
        }
        self.attachmentLabel.frame = CGRectMake(labelX, 0.0f, labelWidth, kLunaPreviewBarHeight);
        // Etiqueta do modo: usuario sabe que a proxima mensagem gera/edita imagem.
        if (self.pendingImageThumbnail != nil) {
            self.attachmentThumbView.image = self.pendingImageThumbnail;
            self.attachmentLabel.text = (self.lunaImageMode == LunaImageModeEdit) ? @"Modo: Editar Foto  [X]" : @"Imagem anexada  [X]";
        } else if (self.lunaImageMode == LunaImageModeCreate) {
            self.attachmentThumbView.image = nil;
            self.attachmentLabel.text = @"Modo: Criar Imagem  [X]";
        } else if (self.lunaImageMode == LunaImageModeNone) {
            self.attachmentLabel.text = @"Anexar imagem";
        }
        self.removeAttachmentButton.frame = CGRectMake(width - kLunaSideMargin - 28.0f,
                                                       floorf((kLunaPreviewBarHeight - 28.0f) / 2.0f),
                                                       28.0f,
                                                       28.0f);
    }

    CGFloat voicePanelY = previewY - voicePanelHeight;
    self.voicePanelView.frame = CGRectMake(0.0f, voicePanelY, width, voicePanelHeight);
    self.voicePanelView.hidden = (voicePanelHeight <= 0.0f);
    if (voicePanelHeight > 0.0f) {
        CGFloat endWidth = 80.0f;
        CGFloat endHeight = 32.0f;
        CGFloat endX = width - kLunaSideMargin - endWidth;
        if (endX < kLunaSideMargin) {
            endX = kLunaSideMargin;
        }
        self.voiceEndButton.frame = CGRectMake(endX,
                                               floorf((voicePanelHeight - endHeight) / 2.0f),
                                               endWidth,
                                               endHeight);
        CGFloat spinnerSize = 20.0f;
        self.voiceSpinner.frame = CGRectMake(kLunaSideMargin,
                                             floorf((voicePanelHeight - spinnerSize) / 2.0f),
                                             spinnerSize,
                                             spinnerSize);
        CGFloat labelX = kLunaSideMargin + spinnerSize + 8.0f;
        CGFloat labelWidth = endX - 10.0f - labelX;
        if (labelWidth < 60.0f) {
            labelWidth = 60.0f;
        }
        self.voiceTranscriptLabel.frame = CGRectMake(labelX, 6.0f, labelWidth, voicePanelHeight - 12.0f);
    }

    CGFloat micX = width - kLunaSideMargin - kLunaMicButtonSize;
    if (micX < kLunaSideMargin) {
        micX = kLunaSideMargin;
    }
    CGFloat pillX = kLunaSideMargin;
    CGFloat pillWidth = micX - kLunaMicButtonGap - pillX;
    if (pillWidth < kLunaPillHeight) {
        pillWidth = kLunaPillHeight;
    }
    CGFloat pillY = floorf((kLunaComposerHeight - kLunaPillHeight) / 2.0f);
    self.inputPillView.frame = CGRectMake(pillX, pillY, pillWidth, kLunaPillHeight);
    self.microphoneButton.frame = CGRectMake(micX,
                                             floorf((kLunaComposerHeight - kLunaMicButtonSize) / 2.0f),
                                             kLunaMicButtonSize,
                                             kLunaMicButtonSize);

    self.attachButton.frame = CGRectMake(4.0f,
                                         (kLunaPillHeight - kLunaAttachButtonSize) / 2.0f,
                                         kLunaAttachButtonSize,
                                         kLunaAttachButtonSize);

    CGFloat sendX = pillWidth - 4.0f - kLunaSendSize;
    self.sendButton.frame = CGRectMake(sendX,
                                       (kLunaPillHeight - kLunaSendSize) / 2.0f,
                                       kLunaSendSize,
                                       kLunaSendSize);
    CGFloat fieldX = 4.0f + kLunaAttachButtonSize + 2.0f;
    CGFloat fieldWidth = sendX - 2.0f - fieldX;
    if (fieldWidth < 0.0f) {
        fieldWidth = 0.0f;
    }
    self.inputField.frame = CGRectMake(fieldX, 0.0f, fieldWidth, kLunaPillHeight);

    CGFloat tableTop = kLunaHeaderHeight;
    CGFloat tableBottom = (voicePanelHeight > 0.0f) ? voicePanelY : ((previewHeight > 0.0f) ? previewY : composerY);
    CGFloat tableHeight = tableBottom - tableTop;
    if (tableHeight < 0.0f) {
        tableHeight = 0.0f;
    }
    self.tableView.frame = CGRectMake(0.0f, tableTop, width, tableHeight);
}

- (void)animateLayoutWithKeyboardInfo:(NSDictionary *)info {
    NSTimeInterval duration = [[info objectForKey:UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    if (duration <= 0.0) {
        duration = 0.25;
    }
    NSInteger curveValue = [[info objectForKey:UIKeyboardAnimationCurveUserInfoKey] integerValue];
    UIViewAnimationOptions options = UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction;
    if (curveValue >= UIViewAnimationCurveEaseInOut && curveValue <= UIViewAnimationCurveLinear) {
        options |= (UIViewAnimationOptions)(curveValue << 16);
    } else {
        options |= UIViewAnimationOptionCurveEaseInOut;
    }
    [UIView animateWithDuration:duration
                          delay:0.0
                        options:options
                     animations:^{
                         [self layoutInterface];
                     }
                     completion:^(BOOL finished) {
                         [self scrollToBottomAnimated:NO];
                     }];
}

- (void)keyboardWillChangeFrame:(NSNotification *)notification {
    NSDictionary *info = [notification userInfo];
    NSValue *frameValue = [info objectForKey:UIKeyboardFrameEndUserInfoKey];
    if (frameValue == nil) {
        return;
    }
    CGRect keyboardFrame = [frameValue CGRectValue];
    CGRect keyboardInView = [self.view convertRect:keyboardFrame fromView:nil];
    CGFloat height = self.view.bounds.size.height;
    CGFloat overlap = height - CGRectGetMinY(keyboardInView);
    if (overlap < 0.0f) {
        overlap = 0.0f;
    }
    if (overlap > height) {
        overlap = height;
    }
    self.keyboardOverlap = overlap;
    [self animateLayoutWithKeyboardInfo:info];
}

- (void)keyboardWillHide:(NSNotification *)notification {
    self.keyboardOverlap = 0.0f;
    [self animateLayoutWithKeyboardInfo:[notification userInfo]];
}

#pragma mark - Modo de voz (Gemini Live API via backend /voice)

- (void)refreshVoiceTranscript {
    NSMutableArray *lines = [NSMutableArray array];
    NSUInteger count = [self.voiceHistory count];
    NSUInteger start = (count > 2) ? (count - 2) : 0;
    for (NSUInteger i = start; i < count; i += 1) {
        [lines addObject:[self.voiceHistory objectAtIndex:i]];
    }
    if ([self.voiceUserText length] > 0) {
        [lines addObject:[@"Você: " stringByAppendingString:self.voiceUserText]];
    }
    if ([self.voiceLunaText length] > 0) {
        [lines addObject:[@"Luna: " stringByAppendingString:self.voiceLunaText]];
    }
    if ([self.voiceStatusText length] > 0) {
        [lines addObject:self.voiceStatusText];
    }
    if ([lines count] == 0) {
        [lines addObject:@"Fale com a Luna pelo microfone."];
    }
    while ([lines count] > 3) {
        [lines removeObjectAtIndex:0];
    }
    self.voiceTranscriptLabel.text = [lines componentsJoinedByString:@"\n"];
}

- (void)updateVoiceInterface {
    BOOL active = self.voiceActive;
    if (active) {
        [self.microphoneButton setImage:LunaStopIconImage(20.0f) forState:UIControlStateNormal];
        self.microphoneButton.backgroundColor = LunaColor(20.0f, 20.0f, 20.0f);
        self.microphoneButton.layer.borderColor = [LunaColor(255.0f, 138.0f, 138.0f) CGColor];
        self.microphoneButton.accessibilityLabel = @"Encerrar conversa de voz";
    } else {
        [self.microphoneButton setImage:LunaMicrophoneIconImage(20.0f) forState:UIControlStateNormal];
        self.microphoneButton.backgroundColor = [UIColor blackColor];
        self.microphoneButton.layer.borderColor = [[UIColor blackColor] CGColor];
        self.microphoneButton.accessibilityLabel = @"Conversar por voz";
    }
    self.voicePanelView.hidden = !active;
    [self refreshVoiceTranscript];
    [self updateVoiceSpinner];
    [self layoutInterface];
    [self scrollToBottomAnimated:NO];
}

// Indicador de carregamento leve, sempre atualizado na main thread.
- (void)updateVoiceSpinner {
    BOOL show = self.voiceActive && !self.voiceReady;
    self.voiceSpinner.hidden = !show;
    if (show) {
        [self.voiceSpinner startAnimating];
    } else {
        [self.voiceSpinner stopAnimating];
    }
}

- (void)startVoiceConversation {
    if (self.voiceActive) {
        return;
    }
    if (self.connectionState == LunaConnectionStateUnavailable) {
        [self addMessageWithRole:LunaMessageRoleNotice
                            text:@"Servidor indisponível para o modo de voz. Verifique a conexão e tente novamente."];
        return;
    }
    NSString *baseURL = [self configuredServerBaseURL];
    if (baseURL == nil) {
        [self addMessageWithRole:LunaMessageRoleNotice text:@"Nenhum servidor configurado para o modo de voz."];
        return;
    }
    [self.view endEditing:YES];
    self.voiceActive = YES;
    self.voiceReady = NO;
    self.voiceStatusText = @"Conectando ao modo de voz...";
    self.voiceUserText = @"";
    self.voiceLunaText = @"";
    [self.voiceHistory removeAllObjects];
    [self updateVoiceInterface];
    self.voiceClient = [[LunaVoiceClient alloc] initWithDelegate:self];
    [self.voiceClient startWithBaseURL:baseURL];
}

- (void)endVoiceConversationWithMessage:(NSString *)message {
    if (!self.voiceActive) {
        return;
    }
    LunaVoiceClient *client = self.voiceClient;
    self.voiceClient = nil;
    client.delegate = nil;
    [client stop];
    self.voiceActive = NO;
    self.voiceReady = NO;
    self.voiceStatusText = @"";
    self.voiceUserText = @"";
    self.voiceLunaText = @"";
    [self updateVoiceInterface];
    if ([message length] > 0 && ![message isEqualToString:@"Conversa de voz encerrada."]) {
        [self addMessageWithRole:LunaMessageRoleNotice text:message];
    }
}

- (void)microphoneButtonTapped {
    if (self.voiceActive) {
        [self endVoiceConversationWithMessage:@"Conversa de voz encerrada."];
        return;
    }
    [self startVoiceConversation];
}

- (void)endVoiceButtonTapped {
    [self endVoiceConversationWithMessage:@"Conversa de voz encerrada."];
}

- (void)voiceClientDidBecomeReady:(LunaVoiceClient *)client {
    if (client != self.voiceClient || !self.voiceActive) {
        return;
    }
    self.voiceReady = YES;
    self.voiceStatusText = @"Ouvindo — fale com a Luna.";
    [self refreshVoiceTranscript];
    [self updateVoiceSpinner];
}

- (void)voiceClient:(LunaVoiceClient *)client didReceiveInputTranscript:(NSString *)text {
    if (client != self.voiceClient || !self.voiceActive) {
        return;
    }
    NSString *current = (self.voiceUserText != nil) ? self.voiceUserText : @"";
    self.voiceUserText = [current stringByAppendingString:(text != nil ? text : @"")];
    [self refreshVoiceTranscript];
}

- (void)voiceClient:(LunaVoiceClient *)client didReceiveOutputTranscript:(NSString *)text {
    if (client != self.voiceClient || !self.voiceActive) {
        return;
    }
    NSString *current = (self.voiceLunaText != nil) ? self.voiceLunaText : @"";
    self.voiceLunaText = [current stringByAppendingString:(text != nil ? text : @"")];
    [self refreshVoiceTranscript];
}

- (void)voiceClientDidInterrupt:(LunaVoiceClient *)client {
    if (client != self.voiceClient || !self.voiceActive) {
        return;
    }
    self.voiceLunaText = @"";
    self.voiceStatusText = @"Ouvindo — fale com a Luna.";
    [self refreshVoiceTranscript];
}

- (void)voiceClientDidCompleteTurn:(LunaVoiceClient *)client {
    if (client != self.voiceClient || !self.voiceActive) {
        return;
    }
    if ([self.voiceUserText length] > 0) {
        [self.voiceHistory addObject:[@"Você: " stringByAppendingString:self.voiceUserText]];
    }
    if ([self.voiceLunaText length] > 0) {
        [self.voiceHistory addObject:[@"Luna: " stringByAppendingString:self.voiceLunaText]];
    }
    while ([self.voiceHistory count] > 4) {
        [self.voiceHistory removeObjectAtIndex:0];
    }
    self.voiceUserText = @"";
    self.voiceLunaText = @"";
    self.voiceStatusText = @"Ouvindo — fale com a Luna.";
    [self refreshVoiceTranscript];
}

- (void)voiceClient:(LunaVoiceClient *)client didChangeStatus:(NSString *)status {
    if (client != self.voiceClient || !self.voiceActive) {
        return;
    }
    self.voiceStatusText = (status != nil) ? status : @"";
    [self refreshVoiceTranscript];
}

- (void)voiceClient:(LunaVoiceClient *)client didStopWithMessage:(NSString *)message {
    if (client != self.voiceClient) {
        return;
    }
    client.delegate = nil;
    self.voiceClient = nil;
    self.voiceActive = NO;
    self.voiceReady = NO;
    self.voiceStatusText = @"";
    self.voiceUserText = @"";
    self.voiceLunaText = @"";
    [self updateVoiceInterface];
    if ([message length] > 0 && ![message isEqualToString:@"Conversa de voz encerrada."]) {
        [self addMessageWithRole:LunaMessageRoleNotice text:message];
    }
}

- (void)applicationDidEnterBackground:(NSNotification *)notification {
    if (self.voiceActive) {
        [self endVoiceConversationWithMessage:nil];
    }
}

#pragma mark - Configuracao do servidor

- (NSString *)normalizedServerURLString:(NSString *)raw {
    if (raw == nil) {
        return nil;
    }
    NSString *text = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([text length] == 0) {
        return nil;
    }
    if ([text rangeOfString:@"://"].location == NSNotFound) {
        text = [@"https://" stringByAppendingString:text];
    }
    while ([text hasSuffix:@"/"]) {
        text = [text substringToIndex:[text length] - 1];
    }
    if ([[text lowercaseString] hasSuffix:@"/chat"]) {
        text = [text substringToIndex:[text length] - 5];
        while ([text hasSuffix:@"/"]) {
            text = [text substringToIndex:[text length] - 1];
        }
    }
    NSURL *url = [NSURL URLWithString:text];
    if (url == nil || [url scheme] == nil || [url host] == nil || [[url host] length] == 0) {
        return nil;
    }
    NSString *scheme = [[url scheme] lowercaseString];
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) {
        return nil;
    }
    return text;
}

- (void)addServerCandidate:(NSString *)raw toList:(NSMutableArray *)list {
    NSString *normalized = [self normalizedServerURLString:raw];
    if (normalized == nil) {
        return;
    }
    if ([list containsObject:normalized]) {
        return;
    }
    [list addObject:normalized];
}

- (NSArray *)autoConfiguredServerURLs {
    NSMutableArray *list = [NSMutableArray array];
    id plistValue = [[NSBundle mainBundle] objectForInfoDictionaryKey:kLunaAutoServerURLsKey];
    if ([plistValue isKindOfClass:[NSArray class]]) {
        NSArray *entries = (NSArray *)plistValue;
        for (NSUInteger i = 0; i < [entries count]; i += 1) {
            id item = [entries objectAtIndex:i];
            if ([item isKindOfClass:[NSString class]]) {
                [self addServerCandidate:(NSString *)item toList:list];
            }
        }
    }
    // Fallback embutido: mesmo Worker configurado em wrangler.toml (nome luna-ipad)
    // publicado na conta Cloudflare do projeto, mais o backend Render de destino.
    [self addServerCandidate:kLunaDefaultWorkerHTTPURL toList:list];
    [self addServerCandidate:kLunaDefaultWorkerHTTPSURL toList:list];
    [self addServerCandidate:kLunaDefaultRenderURL toList:list];
    return list;
}

- (NSArray *)serverCandidatesForDiscovery {
    NSMutableArray *list = [NSMutableArray array];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *stored = [defaults stringForKey:kLunaServerURLKey];
    BOOL manual = [defaults boolForKey:kLunaServerManualKey];
    [self addServerCandidate:stored toList:list];
    if (!manual || [list count] == 0) {
        NSArray *automatic = [self autoConfiguredServerURLs];
        for (NSUInteger i = 0; i < [automatic count]; i += 1) {
            [self addServerCandidate:[automatic objectAtIndex:i] toList:list];
        }
    }
    return list;
}

- (NSString *)configuredServerBaseURL {
    if (self.activeServerBaseURL != nil) {
        NSString *active = [self normalizedServerURLString:self.activeServerBaseURL];
        if (active != nil) {
            return active;
        }
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *stored = [self normalizedServerURLString:[defaults stringForKey:kLunaServerURLKey]];
    if (stored != nil) {
        return stored;
    }
    NSArray *automatic = [self autoConfiguredServerURLs];
    if ([automatic count] > 0) {
        return [automatic objectAtIndex:0];
    }
    return nil;
}

- (void)showConfigAlertWithText:(NSString *)text message:(NSString *)message {
    NSString *currentText = text;
    if (currentText == nil) {
        currentText = [self configuredServerBaseURL];
    }
    if (currentText == nil) {
        currentText = @"";
    }
    NSString *alertMessage = message;
    if (alertMessage == nil) {
        alertMessage = @"A Luna detecta o servidor automaticamente. Para usar uma ponte local ou outro endereço, informe a URL abaixo. Deixe o campo vazio para voltar à detecção automática.";
    }

    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Configurar Servidor"
                                                    message:alertMessage
                                                   delegate:self
                                          cancelButtonTitle:@"Cancelar"
                                          otherButtonTitles:@"Salvar", nil];
    alert.tag = kLunaConfigAlertTag;
    alert.alertViewStyle = UIAlertViewStylePlainTextInput;

    UITextField *field = [alert textFieldAtIndex:0];
    if (field != nil) {
        field.text = currentText;
        field.placeholder = @"http://luna-ipad.uendersonisrael11.workers.dev";
        field.keyboardType = UIKeyboardTypeURL;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.returnKeyType = UIReturnKeyDone;
    }
    [alert show];
}

- (void)configButtonTapped {
    [self.view endEditing:YES];
    [self showConfigAlertWithText:nil message:nil];
}

- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)buttonIndex {
    if (alertView.tag != kLunaConfigAlertTag || buttonIndex != 1) {
        return;
    }
    UITextField *field = [alertView textFieldAtIndex:0];
    NSString *raw = field != nil ? field.text : nil;
    NSString *trimmed = (raw != nil) ? [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

    if ([trimmed length] == 0) {
        // Campo vazio: limpa a configuração manual e volta a detectar o servidor automaticamente.
        [defaults removeObjectForKey:kLunaServerURLKey];
        [defaults removeObjectForKey:kLunaServerManualKey];
        [defaults synchronize];
        self.activeServerBaseURL = nil;
        self.reconnectDelay = kLunaReconnectInitialDelay;
        self.unavailableNoticeShown = NO;
        [self startAutomaticConnectionWithCheckingState:YES];
        return;
    }

    NSString *normalized = [self normalizedServerURLString:raw];
    if (normalized == nil) {
        self.pendingConfigText = raw != nil ? raw : @"";
        return;
    }

    [defaults setObject:normalized forKey:kLunaServerURLKey];
    [defaults setBool:YES forKey:kLunaServerManualKey];
    [defaults synchronize];

    self.activeServerBaseURL = normalized;
    self.reconnectDelay = kLunaReconnectInitialDelay;
    self.unavailableNoticeShown = NO;
    [self startAutomaticConnectionWithCheckingState:YES];
}

- (void)alertView:(UIAlertView *)alertView didDismissWithButtonIndex:(NSInteger)buttonIndex {
    if (alertView.tag == kLunaConfigAlertTag && self.pendingConfigText != nil) {
        NSString *raw = self.pendingConfigText;
        self.pendingConfigText = nil;
        [self showConfigAlertWithText:raw message:@"URL inválida. Informe algo como http://seu-servidor"];
    }
}

#pragma mark - Conexao automatica com o servidor

- (void)applyConnectionState:(LunaConnectionState)state {
    self.connectionState = state;
    NSString *text = @"Conectando...";
    UIColor *color = LunaMutedTextColor();
    if (state == LunaConnectionStateConnected) {
        text = @"Conectado";
        color = LunaColor(123.0f, 216.0f, 143.0f);
    } else if (state == LunaConnectionStateUnavailable) {
        text = @"Servidor indisponível";
        color = LunaColor(255.0f, 180.0f, 180.0f);
    }
    self.connectionLabel.text = text;
    self.connectionLabel.textColor = color;
    [self updateSendButtonState];
}

- (void)startHealthTimer {
    if (self.healthTimer != nil) {
        return;
    }
    self.healthTimer = [NSTimer scheduledTimerWithTimeInterval:kLunaHealthCheckInterval
                                                        target:self
                                                      selector:@selector(periodicHealthCheckFired)
                                                      userInfo:nil
                                                       repeats:YES];
}

- (void)cancelReconnectTimer {
    if (self.reconnectTimer != nil) {
        [self.reconnectTimer invalidate];
        self.reconnectTimer = nil;
    }
}

- (void)scheduleReconnectIfNeeded {
    if (self.connectionState != LunaConnectionStateUnavailable) {
        return;
    }
    if (self.reconnectTimer != nil) {
        return;
    }
    NSTimeInterval delay = self.reconnectDelay;
    if (delay < kLunaReconnectInitialDelay) {
        delay = kLunaReconnectInitialDelay;
    }
    if (delay > kLunaReconnectMaxDelay) {
        delay = kLunaReconnectMaxDelay;
    }
    self.reconnectTimer = [NSTimer scheduledTimerWithTimeInterval:delay
                                                           target:self
                                                         selector:@selector(reconnectTimerFired)
                                                         userInfo:nil
                                                          repeats:NO];
    NSTimeInterval nextDelay = delay * 2.0;
    if (nextDelay > kLunaReconnectMaxDelay) {
        nextDelay = kLunaReconnectMaxDelay;
    }
    self.reconnectDelay = nextDelay;
}

- (void)reconnectTimerFired {
    self.reconnectTimer = nil;
    if (self.connectionState == LunaConnectionStateConnected) {
        return;
    }
    [self startAutomaticConnectionWithCheckingState:NO];
}

- (void)periodicHealthCheckFired {
    if (self.connectionState == LunaConnectionStateConnected) {
        [self checkActiveServerHealth];
    } else if (self.connectionState == LunaConnectionStateUnavailable) {
        if (self.reconnectTimer == nil) {
            [self scheduleReconnectIfNeeded];
        }
    }
}

- (void)applicationWillEnterForeground:(NSNotification *)notification {
    self.connectionGeneration = self.connectionGeneration + 1;
    self.healthCheckInFlight = NO;
    if (self.connectionState == LunaConnectionStateConnected) {
        [self checkActiveServerHealth];
    } else {
        BOOL showChecking = (self.connectionState == LunaConnectionStateChecking);
        [self startAutomaticConnectionWithCheckingState:showChecking];
    }
}

- (void)probeServerURL:(NSString *)baseURL completion:(void (^)(BOOL ok))completion {
    if ([baseURL length] == 0) {
        if (completion != nil) {
            completion(NO);
        }
        return;
    }
    NSURL *url = [NSURL URLWithString:[baseURL stringByAppendingString:@"/ping"]];
    if (url == nil) {
        if (completion != nil) {
            completion(NO);
        }
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:kLunaPingTimeoutSeconds];
    [request setHTTPMethod:@"GET"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"LunaIA/2.10" forHTTPHeaderField:@"User-Agent"];
    __weak LunaChatViewController *weakSelf = self;
    [NSURLConnection sendAsynchronousRequest:request
                                       queue:[NSOperationQueue mainQueue]
                           completionHandler:^(NSURLResponse *response, NSData *data, NSError *error) {
        LunaChatViewController *strongSelf = weakSelf;
        if (strongSelf == nil) {
            return;
        }
        BOOL ok = NO;
        if (error == nil && [response isKindOfClass:[NSHTTPURLResponse class]] && [data length] > 0) {
            NSInteger statusCode = [(NSHTTPURLResponse *)response statusCode];
            if (statusCode >= 200 && statusCode < 300) {
                NSError *parseError = nil;
                id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&parseError];
                if ([parsed isKindOfClass:[NSDictionary class]]) {
                    id value = [(NSDictionary *)parsed objectForKey:@"ok"];
                    if ([value isKindOfClass:[NSNumber class]] && [value boolValue]) {
                        ok = YES;
                    }
                }
            }
        }
        if (completion != nil) {
            completion(ok);
        }
    }];
}

- (void)startAutomaticConnectionWithCheckingState:(BOOL)showChecking {
    [self cancelReconnectTimer];
    self.connectionGeneration = self.connectionGeneration + 1;
    NSUInteger generation = self.connectionGeneration;
    self.healthCheckInFlight = YES;
    if (showChecking) {
        [self applyConnectionState:LunaConnectionStateChecking];
    }
    NSArray *candidates = [self serverCandidatesForDiscovery];
    if ([candidates count] == 0) {
        [self markConnectionUnavailableWithGeneration:generation showNotice:YES];
        return;
    }
    [self probeCandidates:candidates atIndex:0 generation:generation];
}

- (void)probeCandidates:(NSArray *)candidates atIndex:(NSUInteger)index generation:(NSUInteger)generation {
    if (generation != self.connectionGeneration) {
        return;
    }
    if (index >= [candidates count]) {
        self.healthCheckInFlight = NO;
        [self markConnectionUnavailableWithGeneration:generation showNotice:YES];
        return;
    }
    NSString *baseURL = [candidates objectAtIndex:index];
    __weak LunaChatViewController *weakSelf = self;
    [self probeServerURL:baseURL completion:^(BOOL ok) {
        LunaChatViewController *strongSelf = weakSelf;
        if (strongSelf == nil || generation != strongSelf.connectionGeneration) {
            return;
        }
        if (ok) {
            strongSelf.healthCheckInFlight = NO;
            [strongSelf activateServerBaseURL:baseURL];
            return;
        }
        [strongSelf probeCandidates:candidates atIndex:index + 1 generation:generation];
    }];
}

- (void)activateServerBaseURL:(NSString *)baseURL {
    NSString *normalized = [self normalizedServerURLString:baseURL];
    if (normalized == nil) {
        return;
    }
    self.activeServerBaseURL = normalized;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *stored = [defaults stringForKey:kLunaServerURLKey];
    BOOL manual = [defaults boolForKey:kLunaServerManualKey];
    if (!manual || stored == nil || ![stored isEqualToString:normalized]) {
        [defaults setObject:normalized forKey:kLunaServerURLKey];
        if (!manual) {
            [defaults setBool:NO forKey:kLunaServerManualKey];
        }
        [defaults synchronize];
    }
    self.reconnectDelay = kLunaReconnectInitialDelay;
    self.unavailableNoticeShown = NO;
    [self cancelReconnectTimer];
    [self applyConnectionState:LunaConnectionStateConnected];
}

- (void)markConnectionUnavailableWithGeneration:(NSUInteger)generation showNotice:(BOOL)showNotice {
    if (generation != self.connectionGeneration) {
        return;
    }
    self.healthCheckInFlight = NO;
    [self applyConnectionState:LunaConnectionStateUnavailable];
    if (showNotice && !self.unavailableNoticeShown) {
        self.unavailableNoticeShown = YES;
        [self addNoticeOnce:@"Não foi possível conectar ao servidor. Verifique a internet do iPad ou toque na engrenagem para configurar o servidor manualmente. Tentando reconectar automaticamente..."];
    }
    [self scheduleReconnectIfNeeded];
}

- (void)checkActiveServerHealth {
    if (self.healthCheckInFlight || self.sending) {
        return;
    }
    NSString *baseURL = [self configuredServerBaseURL];
    if (baseURL == nil) {
        [self startAutomaticConnectionWithCheckingState:NO];
        return;
    }
    self.connectionGeneration = self.connectionGeneration + 1;
    NSUInteger generation = self.connectionGeneration;
    self.healthCheckInFlight = YES;
    __weak LunaChatViewController *weakSelf = self;
    [self probeServerURL:baseURL completion:^(BOOL ok) {
        LunaChatViewController *strongSelf = weakSelf;
        if (strongSelf == nil || generation != strongSelf.connectionGeneration) {
            return;
        }
        strongSelf.healthCheckInFlight = NO;
        if (ok) {
            if (strongSelf.connectionState != LunaConnectionStateConnected) {
                [strongSelf activateServerBaseURL:baseURL];
            }
        } else {
            [strongSelf markConnectionUnavailableWithGeneration:generation showNotice:YES];
        }
    }];
}

- (void)handleTransportFailure {
    if (self.connectionState == LunaConnectionStateConnected || self.connectionState == LunaConnectionStateChecking) {
        self.unavailableNoticeShown = YES;
        [self applyConnectionState:LunaConnectionStateUnavailable];
    }
    [self scheduleReconnectIfNeeded];
}

- (void)confirmActiveServerReachable {
    if (self.connectionState == LunaConnectionStateConnected) {
        return;
    }
    self.reconnectDelay = kLunaReconnectInitialDelay;
    self.unavailableNoticeShown = NO;
    [self cancelReconnectTimer];
    [self applyConnectionState:LunaConnectionStateConnected];
}

- (void)addNoticeOnce:(NSString *)text {
    LunaMessage *last = [self.messages lastObject];
    if (last != nil && last.role == LunaMessageRoleNotice && [last.text isEqualToString:text]) {
        return;
    }
    [self addMessageWithRole:LunaMessageRoleNotice text:text];
}

#pragma mark - Tabela de mensagens

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[self.messages count] + (self.sending ? 1 : 0);
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row >= (NSInteger)[self.messages count]) {
        return kLunaTypingRowHeight;
    }
    LunaMessage *message = [self.messages objectAtIndex:indexPath.row];
    return LunaMessageRowHeight(message.role, message.text, message.thumbnail, tableView.bounds.size.width);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.row >= (NSInteger)[self.messages count]) {
        LunaTypingCell *cell = (LunaTypingCell *)[tableView dequeueReusableCellWithIdentifier:kLunaTypingCellIdentifier];
        if (cell == nil) {
            cell = [[LunaTypingCell alloc] initWithStyle:UITableViewCellStyleDefault
                                         reuseIdentifier:kLunaTypingCellIdentifier];
        }
        [cell setTypingText:(self.typingStatusText != nil ? self.typingStatusText : @"Luna está digitando...")];
        [cell startPulsing];
        return cell;
    }

    LunaMessageCell *cell = (LunaMessageCell *)[tableView dequeueReusableCellWithIdentifier:kLunaMessageCellIdentifier];
    if (cell == nil) {
        cell = [[LunaMessageCell alloc] initWithStyle:UITableViewCellStyleDefault
                                      reuseIdentifier:kLunaMessageCellIdentifier];
    }
    LunaMessage *message = [self.messages objectAtIndex:indexPath.row];
    [cell configureWithMessage:message];
    return cell;
}

#pragma mark - Imagem e anexos

- (void)updateAttachmentBar {
    [self layoutInterface];
    [self scrollToBottomAnimated:NO];
}

// Botao "+": menu nativo (UIActionSheet) compativel com iOS 7.
- (void)plusButtonTapped {
    if (self.sending) {
        return;
    }
    [self.view endEditing:YES];
    UIActionSheet *sheet = [[UIActionSheet alloc] initWithTitle:@"O que voce deseja?"
                                                       delegate:self
                                              cancelButtonTitle:@"Cancelar"
                                         destructiveButtonTitle:nil
                                              otherButtonTitles:@"Criar Imagem", @"Editar Foto (Galeria)", nil];
    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
        CGRect sourceRect = [self.attachButton convertRect:self.attachButton.bounds toView:self.view];
        [sheet showFromRect:sourceRect inView:self.view animated:YES];
    } else {
        [sheet showInView:self.view];
    }
}

- (void)actionSheet:(UIActionSheet *)actionSheet clickedButtonAtIndex:(NSInteger)buttonIndex {
    if (buttonIndex == actionSheet.cancelButtonIndex) {
        return;
    }
    NSString *title = [actionSheet buttonTitleAtIndex:buttonIndex];
    if ([title isEqualToString:@"Criar Imagem"]) {
        self.lunaImageMode = LunaImageModeCreate;
        self.pendingImageData = nil;
        self.pendingImageThumbnail = nil;
        self.attachmentThumbView.image = nil;
    } else if ([title isEqualToString:@"Editar Foto (Galeria)"]) {
        self.lunaImageMode = LunaImageModeEdit;
        [self openPhotoPicker];
        return;
    } else if ([title isEqualToString:@"Salvar na Galeria"]) {
        if (self.pendingSaveThumbnail != nil) {
            UIImageWriteToSavedPhotosAlbum(self.pendingSaveThumbnail, self, nil, nil);
            [self addMessageWithRole:LunaMessageRoleNotice text:@"Imagem salva na Galeria."];
        }
        self.pendingSaveThumbnail = nil;
        return;
    }
    [self updateAttachmentBar];
    [self updateSendButtonState];
}

// Tocar numa imagem do chat oferece salva-la na Galeria.
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
    if (indexPath.row >= (NSInteger)[self.messages count]) {
        return;
    }
    LunaMessage *message = [self.messages objectAtIndex:indexPath.row];
    if (message.thumbnail != nil) {
        self.pendingSaveThumbnail = message.thumbnail;
        UIActionSheet *sheet = [[UIActionSheet alloc] initWithTitle:@"Imagem"
                                                           delegate:self
                                                  cancelButtonTitle:@"Cancelar"
                                             destructiveButtonTitle:nil
                                                  otherButtonTitles:@"Salvar na Galeria", nil];
        if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
            CGRect cellRect = [tableView rectForRowAtIndexPath:indexPath];
            [sheet showFromRect:cellRect inView:self.view animated:YES];
        } else {
            [sheet showInView:self.view];
        }
    }
}

- (void)openPhotoPicker {
    if (![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypePhotoLibrary]) {
        UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Galeria indisponível"
                                                        message:@"Não foi possível acessar a galeria de fotos neste aparelho."
                                                       delegate:nil
                                              cancelButtonTitle:@"OK"
                                              otherButtonTitles:nil];
        [alert show];
        return;
    }

    if (self.imagePopover != nil) {
        self.imagePopover.delegate = nil;
        [self.imagePopover dismissPopoverAnimated:NO];
        self.imagePopover = nil;
    }

    UIImagePickerController *picker = [[UIImagePickerController alloc] init];
    picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
    picker.delegate = self;
    picker.allowsEditing = NO;

    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
        UIPopoverController *popover = [[UIPopoverController alloc] initWithContentViewController:picker];
        popover.delegate = self;
        self.imagePopover = popover;
        CGRect sourceRect = [self.attachButton convertRect:self.attachButton.bounds toView:self.view];
        [popover presentPopoverFromRect:sourceRect
                                 inView:self.view
               permittedArrowDirections:UIPopoverArrowDirectionAny
                               animated:YES];
    } else {
        [self presentViewController:picker animated:YES completion:nil];
    }
}

- (void)removeAttachmentButtonTapped {
    if (self.sending) {
        return;
    }
    self.pendingImageData = nil;
    self.pendingImageThumbnail = nil;
    self.attachmentThumbView.image = nil;
    self.lunaImageMode = LunaImageModeNone;
    [self updateAttachmentBar];
    [self updateSendButtonState];
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    if (self.imagePopover != nil) {
        UIPopoverController *popover = self.imagePopover;
        self.imagePopover = nil;
        popover.delegate = nil;
        [popover dismissPopoverAnimated:YES];
    } else {
        [picker dismissViewControllerAnimated:YES completion:nil];
    }
}

- (void)popoverControllerDidDismissPopover:(UIPopoverController *)popoverController {
    if (popoverController == self.imagePopover) {
        self.imagePopover = nil;
    }
}

- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary *)info {
    UIImage *original = [info objectForKey:UIImagePickerControllerOriginalImage];
    if (self.imagePopover != nil) {
        UIPopoverController *popover = self.imagePopover;
        self.imagePopover = nil;
        popover.delegate = nil;
        [popover dismissPopoverAnimated:YES];
    } else {
        [picker dismissViewControllerAnimated:YES completion:nil];
    }
    if (original == nil) {
        return;
    }

    __weak LunaChatViewController *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        @autoreleasepool {
            UIImage *reduzida = LunaResizedImage(original, (CGFloat)kLunaMaxImageDimension);
            NSData *jpegData = nil;
            UIImage *thumbnail = nil;
            if (reduzida != nil) {
                jpegData = UIImageJPEGRepresentation(reduzida, kLunaImageJPEGQuality);
                thumbnail = LunaResizedImage(reduzida, kLunaThumbnailMaxDimension);
            }
            reduzida = nil;

            dispatch_async(dispatch_get_main_queue(), ^{
                LunaChatViewController *strongSelf = weakSelf;
                if (strongSelf == nil) {
                    return;
                }
                if (jpegData == nil || [jpegData length] == 0 || thumbnail == nil) {
                    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Imagem inválida"
                                                                    message:@"Não foi possível preparar a imagem. Escolha outra foto."
                                                                   delegate:nil
                                                          cancelButtonTitle:@"OK"
                                                          otherButtonTitles:nil];
                    [alert show];
                    return;
                }
                strongSelf.pendingImageData = jpegData;
                strongSelf.pendingImageThumbnail = thumbnail;
                strongSelf.attachmentThumbView.image = thumbnail;
                [strongSelf updateAttachmentBar];
                [strongSelf updateSendButtonState];
            });
        }
    });
}

- (NSString *)typingStatusForMessage:(NSString *)message hasImage:(BOOL)hasImage {
    if (hasImage) {
        return @"Analisando imagem...";
    }
    NSString *lower = [message lowercaseString];
    NSArray *termos = [NSArray arrayWithObjects:
        @"clima", @"previs", @"tempo em", @"tempo hoje", @"tempo agora", @"chover", @"chuva", @"temperatura",
        @"notíci", @"notici", @"manchete", @"jornal", @"hoje", @"agora", @"atual", @"recente", @"ultim",
        @"lançamento", @"lancamento", @"lançou", @"preço", @"preco", @"cotação", @"cotacao", @"dólar", @"dolar",
        @"euro", @"bitcoin", @"bolsa", @"placar", @"jogo", @"resultado", @"campeonato", @"eleição", @"eleicao",
        @"pesquis", @"procurar", @"buscar", @"internet", @"versão", @"versao", @"2025", @"2026", @"2027", @"2028",
        nil];
    for (NSUInteger i = 0; i < [termos count]; i += 1) {
        NSString *termo = [termos objectAtIndex:i];
        if ([lower rangeOfString:termo].location != NSNotFound) {
            return @"Buscando dados...";
        }
    }
    return @"Luna está digitando...";
}

- (void)showSourcesIfAny:(NSArray *)fontes {
    if (![fontes isKindOfClass:[NSArray class]] || [fontes count] == 0) {
        return;
    }
    NSMutableArray *linhas = [NSMutableArray array];
    for (NSUInteger i = 0; i < [fontes count] && [linhas count] < 5; i += 1) {
        id item = [fontes objectAtIndex:i];
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *dic = (NSDictionary *)item;
        id urlObj = [dic objectForKey:@"url"];
        if (![urlObj isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *url = (NSString *)urlObj;
        if ([url length] == 0 || ([url rangeOfString:@"http://"].location != 0 && [url rangeOfString:@"https://"].location != 0)) {
            continue;
        }
        id tituloObj = [dic objectForKey:@"titulo"];
        NSString *titulo = [tituloObj isKindOfClass:[NSString class]] ? (NSString *)tituloObj : @"";
        if ([titulo length] == 0) {
            titulo = url;
        }
        if ([titulo length] > 110) {
            titulo = [[titulo substringToIndex:110] stringByAppendingString:@"..."];
        }
        NSString *linha = [NSString stringWithFormat:@"%lu. %@\n%@", (unsigned long)([linhas count] + 1), titulo, url];
        [linhas addObject:linha];
    }
    if ([linhas count] == 0) {
        return;
    }
    NSString *texto = [NSString stringWithFormat:@"Fontes:\n%@", [linhas componentsJoinedByString:@"\n\n"]];
    [self addMessageWithRole:LunaMessageRoleNotice text:texto];
}

#pragma mark - Conversa

- (void)trimMessagesIfNeeded {
    while ([self.messages count] > kLunaMaxMessages) {
        [self.messages removeObjectAtIndex:0];
    }
}

- (void)addMessageWithRole:(LunaMessageRole)role text:(NSString *)text {
    if ([text length] == 0) {
        return;
    }
    [self.messages addObject:[LunaMessage messageWithRole:role text:text]];
    [self trimMessagesIfNeeded];
    [self.tableView reloadData];
    [self scrollToBottomAnimated:YES];
}

- (void)scrollToBottomAnimated:(BOOL)animated {
    NSInteger rows = [self.tableView numberOfRowsInSection:0];
    if (rows <= 0) {
        return;
    }
    NSIndexPath *lastIndexPath = [NSIndexPath indexPathForRow:(rows - 1) inSection:0];
    [self.tableView scrollToRowAtIndexPath:lastIndexPath
                          atScrollPosition:UITableViewScrollPositionBottom
                                  animated:animated];
}

- (void)updateSendButtonState {
    NSString *text = [self.inputField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL hasImage = (self.pendingImageData != nil);
    BOOL connected = (self.connectionState == LunaConnectionStateConnected);
    BOOL canSend = (([text length] > 0) || hasImage) && !self.sending && connected;
    self.sendButton.enabled = canSend;
    self.sendButton.alpha = canSend ? 1.0f : 0.35f;
    self.attachButton.enabled = !self.sending;
    self.attachButton.alpha = self.sending ? 0.35f : 1.0f;
}

- (void)inputTextChanged {
    [self updateSendButtonState];
}

- (void)cancelCurrentRequest {
    NSURLConnection *activeConnection = self.connection;
    self.connection = nil;
    [activeConnection cancel];
    self.responseData = nil;
    self.responseStatusCode = 0;
}

- (void)composeButtonTapped {
    [self.view endEditing:YES];
    if (self.voiceActive) {
        [self endVoiceConversationWithMessage:nil];
    }
    if (self.imagePopover != nil) {
        UIPopoverController *popover = self.imagePopover;
        self.imagePopover = nil;
        popover.delegate = nil;
        [popover dismissPopoverAnimated:NO];
    }
    [self cancelCurrentRequest];
    self.sending = NO;
    self.typingStatusText = nil;
    [UIApplication sharedApplication].networkActivityIndicatorVisible = NO;
    self.inputField.text = @"";
    self.pendingImageData = nil;
    self.pendingImageThumbnail = nil;
    self.attachmentThumbView.image = nil;
    [self.messages removeAllObjects];
    [self.messages addObject:[LunaMessage messageWithRole:LunaMessageRoleLuna
                                                     text:@"Olá! Eu sou a Luna. Como posso ajudar você hoje?"]];
    [self updateSendButtonState];
    [self layoutInterface];
    [self.tableView reloadData];
    [self scrollToBottomAnimated:NO];
}

- (void)beginSending {
    self.sending = YES;
    [self updateSendButtonState];
    [UIApplication sharedApplication].networkActivityIndicatorVisible = YES;
    [self.tableView reloadData];
    [self scrollToBottomAnimated:YES];
}

- (void)endSending {
    self.sending = NO;
    self.typingStatusText = nil;
    [UIApplication sharedApplication].networkActivityIndicatorVisible = NO;
    [self updateSendButtonState];
    [self.tableView reloadData];
}

- (void)sendButtonTapped {
    [self sendMessage];
}

- (void)sendMessage {
    if (self.sending) {
        return;
    }
    NSString *message = [self.inputField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL hasImage = (self.pendingImageData != nil);
    if ([message length] == 0 && !hasImage) {
        return;
    }
    if ([message length] > kLunaMaxMessageLength) {
        UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Mensagem muito longa"
                                                        message:@"O limite é de 2000 caracteres."
                                                       delegate:nil
                                              cancelButtonTitle:@"OK"
                                              otherButtonTitles:nil];
        [alert show];
        return;
    }

    if (self.connectionState == LunaConnectionStateChecking) {
        [self addNoticeOnce:@"Conectando ao servidor. Aguarde um instante e tente novamente."];
        return;
    }
    if (self.connectionState == LunaConnectionStateUnavailable) {
        [self addNoticeOnce:@"Servidor indisponível. Tentando reconectar automaticamente; toque na engrenagem para configurar outro endereço."];
        [self startAutomaticConnectionWithCheckingState:NO];
        return;
    }

    NSString *baseURL = [self configuredServerBaseURL];
    if (baseURL == nil) {
        [self.view endEditing:YES];
        [self showConfigAlertWithText:nil message:@"Não foi possível descobrir o servidor automaticamente. Informe a URL do servidor abaixo."];
        return;
    }

    BOOL modoImagem = (self.lunaImageMode != LunaImageModeNone);
    if (modoImagem && [message length] == 0) {
        UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Descreva a imagem"
                                                        message:@"Escreva o que a Luna deve criar ou editar na imagem."
                                                       delegate:nil
                                              cancelButtonTitle:@"OK"
                                              otherButtonTitles:nil];
        [alert show];
        return;
    }
    NSString *caminho = modoImagem ? @"/api/image" : @"/chat";
    NSURL *url = [NSURL URLWithString:[baseURL stringByAppendingString:caminho]];
    if (url == nil) {
        [self addMessageWithRole:LunaMessageRoleNotice text:@"A URL configurada é inválida. Toque na engrenagem para configurar o servidor."];
        return;
    }

    NSMutableDictionary *payload = [NSMutableDictionary dictionary];
    if (modoImagem) {
        [payload setObject:message forKey:@"prompt"];
    } else {
        [payload setObject:message forKey:@"mensagem"];
    }
    NSData *imagemParaEnviar = self.pendingImageData;
    if (hasImage && imagemParaEnviar != nil) {
        NSString *base64 = LunaBase64String(imagemParaEnviar);
        if ([base64 length] > 0) {
            [payload setObject:base64 forKey:@"imagem"];
        }
    }
    self.imageResponsePending = modoImagem;
    NSError *jsonError = nil;
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:&jsonError];
    imagemParaEnviar = nil;
    payload = nil;
    if (body == nil) {
        [self addMessageWithRole:LunaMessageRoleNotice text:@"Não foi possível preparar a mensagem."];
        return;
    }

    NSString *statusText = [self typingStatusForMessage:message hasImage:hasImage];
    self.typingStatusText = statusText;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:120.0];
    [request setHTTPMethod:@"POST"];
    [request setValue:@"application/json; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"LunaIA/2.10" forHTTPHeaderField:@"User-Agent"];
    [request setHTTPBody:body];
    body = nil;

    UIImage *thumbnail = hasImage ? self.pendingImageThumbnail : nil;
    self.inputField.text = @"";
    self.pendingImageData = nil;
    self.pendingImageThumbnail = nil;
    self.attachmentThumbView.image = nil;
    self.lunaImageMode = LunaImageModeNone;
    [self layoutInterface];

    [self.messages addObject:[LunaMessage messageWithRole:LunaMessageRoleUser text:message thumbnail:thumbnail]];
    [self trimMessagesIfNeeded];
    [self beginSending];

    self.responseStatusCode = 0;
    self.responseData = [NSMutableData data];
    self.connection = [[NSURLConnection alloc] initWithRequest:request delegate:self];
    if (self.connection == nil) {
        self.responseData = nil;
        [self endSending];
        [self addMessageWithRole:LunaMessageRoleNotice text:@"Não foi possível iniciar a conexão com o servidor."];
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (!self.sending) {
        [self sendMessage];
    }
    return YES;
}

#pragma mark - Resposta do servidor

- (void)connection:(NSURLConnection *)connection didReceiveResponse:(NSURLResponse *)response {
    if (connection != self.connection) {
        return;
    }
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        self.responseStatusCode = [(NSHTTPURLResponse *)response statusCode];
    }
    [self.responseData setLength:0];
}

- (void)connection:(NSURLConnection *)connection didReceiveData:(NSData *)data {
    if (connection != self.connection) {
        return;
    }
    if (data != nil) {
        [self.responseData appendData:data];
    }
}

- (void)handleResponseData:(NSData *)data statusCode:(NSInteger)statusCode {
    NSDictionary *json = nil;
    if ([data length] > 0) {
        NSError *parseError = nil;
        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&parseError];
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            json = (NSDictionary *)parsed;
        }
    }

    NSString *resposta = nil;
    if ([[json objectForKey:@"resposta"] isKindOfClass:[NSString class]]) {
        resposta = [json objectForKey:@"resposta"];
    }
    NSString *erro = nil;
    if ([[json objectForKey:@"erro"] isKindOfClass:[NSString class]]) {
        erro = [json objectForKey:@"erro"];
    }
    NSArray *fontes = nil;
    if ([[json objectForKey:@"fontes"] isKindOfClass:[NSArray class]]) {
        fontes = [json objectForKey:@"fontes"];
    }

    if (statusCode >= 200 && statusCode < 300 && [resposta length] > 0) {
        [self confirmActiveServerReachable];
        [self addMessageWithRole:LunaMessageRoleLuna text:resposta];
        [self showSourcesIfAny:fontes];
        return;
    }

    if ([erro length] > 0) {
        [self addMessageWithRole:LunaMessageRoleNotice text:erro];
    } else if (statusCode == 404) {
        [self addMessageWithRole:LunaMessageRoleNotice text:@"Servidor não encontrado (HTTP 404). Verifique a URL configurada."];
    } else if (statusCode >= 400) {
        [self addMessageWithRole:LunaMessageRoleNotice
                            text:[NSString stringWithFormat:@"O servidor respondeu com erro (HTTP %ld). Tente novamente.", (long)statusCode]];
    } else if ([resposta length] == 0) {
        [self addMessageWithRole:LunaMessageRoleNotice text:@"O servidor enviou uma resposta inválida."];
    } else {
        [self addMessageWithRole:LunaMessageRoleNotice text:@"Não consegui responder agora. Tente novamente."];
    }
}

// Resposta de /api/image: { imagem(base64 JPEG), mimeType?, erro? }.
- (void)handleImageResponseData:(NSData *)data statusCode:(NSInteger)statusCode {
    NSDictionary *json = nil;
    if ([data length] > 0) {
        NSError *parseError = nil;
        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&parseError];
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            json = (NSDictionary *)parsed;
        }
    }
    NSString *erro = nil;
    if ([[json objectForKey:@"erro"] isKindOfClass:[NSString class]]) {
        erro = [json objectForKey:@"erro"];
    }
    NSString *base64 = nil;
    if ([[json objectForKey:@"imagem"] isKindOfClass:[NSString class]]) {
        base64 = [json objectForKey:@"imagem"];
    }
    if (statusCode >= 200 && statusCode < 300 && [base64 length] > 0) {
        [self confirmActiveServerReachable];
        __weak LunaChatViewController *weakSelf = self;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            @autoreleasepool {
                NSData *imgData = [[NSData alloc] initWithBase64EncodedString:base64 options:0];
                UIImage *original = (imgData != nil) ? [UIImage imageWithData:imgData] : nil;
                UIImage *thumb = (original != nil) ? LunaResizedImage(original, 240.0f) : nil;
                imgData = nil;
                original = nil;
                dispatch_async(dispatch_get_main_queue(), ^{
                    LunaChatViewController *strongSelf = weakSelf;
                    if (strongSelf == nil) {
                        return;
                    }
                    if (thumb == nil) {
                        [strongSelf addMessageWithRole:LunaMessageRoleNotice text:@"A imagem foi gerada mas nao foi possível exibi-la."];
                        return;
                    }
                    LunaMessage *msg = [LunaMessage messageWithRole:LunaMessageRoleLuna text:@"Imagem pronta. Toque nela para salvar na Galeria." thumbnail:thumb];
                    [strongSelf.messages addObject:msg];
                    [strongSelf enforceImageMemoryLimit];
                    [strongSelf trimMessagesIfNeeded];
                    [strongSelf.tableView reloadData];
                    [strongSelf scrollToBottomAnimated:YES];
                });
            }
        });
        return;
    }
    if ([erro length] > 0) {
        [self addMessageWithRole:LunaMessageRoleNotice text:erro];
    } else if (statusCode >= 400) {
        [self addMessageWithRole:LunaMessageRoleNotice text:[NSString stringWithFormat:@"O servidor de imagens respondeu com erro (HTTP %ld).", (long)statusCode]];
    } else {
        [self addMessageWithRole:LunaMessageRoleNotice text:@"Não foi possível gerar/editar a imagem agora. Tente novamente."];
    }
}

// Mantem no maximo kLunaMaxImagesInMemory miniaturas na RAM; descarta as antigas.
- (void)enforceImageMemoryLimit {
    NSMutableArray *indices = [NSMutableArray array];
    for (NSUInteger i = 0; i < [self.messages count]; i++) {
        LunaMessage *m = [self.messages objectAtIndex:i];
        if (m.thumbnail != nil) {
            [indices addObject:@(i)];
        }
    }
    if ([indices count] > kLunaMaxImagesInMemory) {
        NSUInteger remover = [indices count] - kLunaMaxImagesInMemory;
        for (NSUInteger i = 0; i < remover; i++) {
            LunaMessage *m = [self.messages objectAtIndex:[indices[i] unsignedIntegerValue]];
            m.thumbnail = nil;
        }
    }
}

- (void)connectionDidFinishLoading:(NSURLConnection *)connection {
    if (connection != self.connection) {
        return;
    }
    NSData *data = self.responseData;
    NSInteger statusCode = self.responseStatusCode;
    BOOL eraImagem = self.imageResponsePending;
    self.imageResponsePending = NO;
    self.connection = nil;
    self.responseData = nil;
    [self endSending];
    if (eraImagem) {
        [self handleImageResponseData:data statusCode:statusCode];
    } else {
        [self handleResponseData:data statusCode:statusCode];
    }
}

- (void)connection:(NSURLConnection *)connection didFailWithError:(NSError *)error {
    if (connection != self.connection) {
        return;
    }
    self.connection = nil;
    self.responseData = nil;
    [self endSending];

    NSInteger code = [error code];
    if (code == NSURLErrorCancelled) {
        return;
    }
    NSString *message = nil;
    if (code == NSURLErrorTimedOut) {
        message = @"Tempo esgotado ao falar com o servidor. Tentando reconectar automaticamente...";
    } else if (code == NSURLErrorNotConnectedToInternet || code == NSURLErrorNetworkConnectionLost) {
        message = @"Sem conexão com a internet. Verifique a rede do iPad; tentando reconectar automaticamente...";
    } else if (code == NSURLErrorCannotFindHost || code == NSURLErrorCannotConnectToHost) {
        message = @"Não foi possível conectar ao servidor. Tentando reconectar automaticamente; toque na engrenagem para configurar outro endereço.";
    } else if (code == NSURLErrorSecureConnectionFailed || code == NSURLErrorServerCertificateUntrusted || code == NSURLErrorServerCertificateHasBadDate || code == NSURLErrorServerCertificateNotYetValid || code == NSURLErrorServerCertificateHasUnknownRoot) {
        message = @"Falha na conexão segura. Verifique a URL (use https://) e a compatibilidade TLS do servidor.";
    } else {
        message = @"Não foi possível conectar ao servidor. Tentando reconectar automaticamente; toque na engrenagem para configurar outro endereço.";
    }
    [self addMessageWithRole:LunaMessageRoleNotice text:message];
    [self handleTransportFailure];
}

@end
