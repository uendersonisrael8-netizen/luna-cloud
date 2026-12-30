#import "LunaChatViewController.h"
#import <QuartzCore/QuartzCore.h>

static NSString * const kLunaServerURLKey = @"LunaServerURL";
static NSInteger const kLunaConfigAlertTag = 1001;
static NSUInteger const kLunaMaxMessageLength = 2000;

static UIColor *LunaColor(CGFloat r, CGFloat g, CGFloat b) {
    return [UIColor colorWithRed:(r / 255.0f) green:(g / 255.0f) blue:(b / 255.0f) alpha:1.0f];
}

@interface LunaChatViewController () <UITextFieldDelegate, UIAlertViewDelegate, NSURLConnectionDataDelegate>

@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIActivityIndicatorView *activityIndicator;
@property (nonatomic, strong) UIButton *configButton;
@property (nonatomic, strong) UIView *headerSeparator;

@property (nonatomic, strong) UITextView *chatTextView;
@property (nonatomic, strong) UIView *composerView;
@property (nonatomic, strong) UIView *composerSeparator;
@property (nonatomic, strong) UITextField *inputField;
@property (nonatomic, strong) UIButton *sendButton;

@property (nonatomic, strong) NSMutableString *transcriptText;
@property (nonatomic, strong) NSURLConnection *connection;
@property (nonatomic, strong) NSMutableData *responseData;
@property (nonatomic, assign) NSInteger responseStatusCode;
@property (nonatomic, assign) BOOL sending;
@property (nonatomic, assign) CGFloat keyboardOverlap;
@property (nonatomic, copy) NSString *pendingConfigText;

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

    self.view.backgroundColor = LunaColor(14.0f, 16.0f, 23.0f);
    self.transcriptText = [NSMutableString stringWithString:
        @"Luna: Olá! Eu sou a Luna.\n\nToque em \"Configurar Servidor\" e informe a URL do seu servidor no Render para começar."];

    UIColor *panelColor = LunaColor(20.0f, 24.0f, 34.0f);
    UIColor *chatColor = LunaColor(23.0f, 28.0f, 40.0f);
    UIColor *borderColor = LunaColor(43.0f, 51.0f, 70.0f);
    UIColor *textColor = LunaColor(236.0f, 240.0f, 248.0f);
    UIColor *mutedColor = LunaColor(150.0f, 163.0f, 188.0f);
    UIColor *accentColor = LunaColor(59.0f, 130.0f, 246.0f);
    UIColor *configColor = LunaColor(35.0f, 43.0f, 61.0f);

    // Cabecalho
    self.headerView = [[UIView alloc] initWithFrame:CGRectZero];
    self.headerView.backgroundColor = panelColor;

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.backgroundColor = [UIColor clearColor];
    self.titleLabel.text = @"Luna IA";
    self.titleLabel.textColor = textColor;
    self.titleLabel.font = [UIFont boldSystemFontOfSize:27.0f];
    [self.headerView addSubview:self.titleLabel];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.statusLabel.backgroundColor = [UIColor clearColor];
    self.statusLabel.textColor = mutedColor;
    self.statusLabel.font = [UIFont systemFontOfSize:14.0f];
    self.statusLabel.lineBreakMode = UILineBreakModeTailTruncation;
    [self.headerView addSubview:self.statusLabel];

    self.activityIndicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite];
    self.activityIndicator.hidesWhenStopped = YES;
    [self.headerView addSubview:self.activityIndicator];

    self.configButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.configButton.backgroundColor = configColor;
    self.configButton.layer.cornerRadius = 9.0f;
    self.configButton.layer.borderWidth = 1.0f;
    self.configButton.layer.borderColor = borderColor.CGColor;
    self.configButton.titleLabel.font = [UIFont boldSystemFontOfSize:16.0f];
    [self.configButton setTitle:@"Configurar Servidor" forState:UIControlStateNormal];
    [self.configButton setTitleColor:textColor forState:UIControlStateNormal];
    [self.configButton setTitleColor:accentColor forState:UIControlStateHighlighted];
    [self.configButton addTarget:self action:@selector(configButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.configButton];

    self.headerSeparator = [[UIView alloc] initWithFrame:CGRectZero];
    self.headerSeparator.backgroundColor = borderColor;
    [self.headerView addSubview:self.headerSeparator];

    [self.view addSubview:self.headerView];

    // Area de conversa
    self.chatTextView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.chatTextView.backgroundColor = chatColor;
    self.chatTextView.textColor = textColor;
    self.chatTextView.font = [UIFont systemFontOfSize:18.0f];
    self.chatTextView.editable = NO;
    self.chatTextView.selectable = YES;
    self.chatTextView.scrollEnabled = YES;
    self.chatTextView.alwaysBounceVertical = YES;
    self.chatTextView.dataDetectorTypes = UIDataDetectorTypeNone;
    self.chatTextView.contentInset = UIEdgeInsetsMake(8.0f, 8.0f, 8.0f, 8.0f);
    self.chatTextView.layer.cornerRadius = 14.0f;
    self.chatTextView.layer.borderWidth = 1.0f;
    self.chatTextView.layer.borderColor = borderColor.CGColor;
    self.chatTextView.text = self.transcriptText;
    if ([self.chatTextView respondsToSelector:@selector(setKeyboardDismissMode:)]) {
        self.chatTextView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    }
    [self.view addSubview:self.chatTextView];

    // Barra de digitacao
    self.composerView = [[UIView alloc] initWithFrame:CGRectZero];
    self.composerView.backgroundColor = panelColor;

    self.composerSeparator = [[UIView alloc] initWithFrame:CGRectZero];
    self.composerSeparator.backgroundColor = borderColor;
    [self.composerView addSubview:self.composerSeparator];

    self.inputField = [[UITextField alloc] initWithFrame:CGRectZero];
    self.inputField.backgroundColor = LunaColor(28.0f, 34.0f, 49.0f);
    self.inputField.textColor = textColor;
    self.inputField.font = [UIFont systemFontOfSize:19.0f];
    self.inputField.placeholder = @"Digite sua mensagem";
    self.inputField.borderStyle = UITextBorderStyleNone;
    self.inputField.layer.cornerRadius = 10.0f;
    self.inputField.layer.borderWidth = 1.0f;
    self.inputField.layer.borderColor = borderColor.CGColor;
    self.inputField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.inputField.returnKeyType = UIReturnKeySend;
    self.inputField.enablesReturnKeyAutomatically = YES;
    self.inputField.autocapitalizationType = UITextAutocapitalizationTypeSentences;
    self.inputField.autocorrectionType = UITextAutocorrectionTypeYes;
    self.inputField.delegate = self;
    UIView *leftPadding = [[UIView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 14.0f, 46.0f)];
    self.inputField.leftView = leftPadding;
    self.inputField.leftViewMode = UITextFieldViewModeAlways;
    [self.composerView addSubview:self.inputField];

    self.sendButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.sendButton.backgroundColor = accentColor;
    self.sendButton.layer.cornerRadius = 10.0f;
    self.sendButton.titleLabel.font = [UIFont boldSystemFontOfSize:19.0f];
    [self.sendButton setTitle:@"Enviar" forState:UIControlStateNormal];
    [self.sendButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [self.sendButton setTitleColor:LunaColor(210.0f, 224.0f, 255.0f) forState:UIControlStateHighlighted];
    [self.sendButton addTarget:self action:@selector(sendButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.composerView addSubview:self.sendButton];

    [self.view addSubview:self.composerView];

    [self updateIdleStatus];
    [self layoutInterface];

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(keyboardWillChangeFrame:) name:UIKeyboardWillShowNotification object:nil];
    [center addObserver:self selector:@selector(keyboardWillChangeFrame:) name:UIKeyboardWillChangeFrameNotification object:nil];
    [center addObserver:self selector:@selector(keyboardWillHide:) name:UIKeyboardWillHideNotification object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (self.connection != nil) {
        [self.connection cancel];
        self.connection = nil;
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutInterface];
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)interfaceOrientation {
    return YES;
}

- (NSUInteger)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAll;
}

#pragma mark - Layout

- (void)layoutInterface {
    CGRect bounds = self.view.bounds;
    CGFloat width = bounds.size.width;
    CGFloat height = bounds.size.height;
    CGFloat headerHeight = 70.0f;

    self.headerView.frame = CGRectMake(0.0f, 0.0f, width, headerHeight);
    self.headerSeparator.frame = CGRectMake(0.0f, headerHeight - 1.0f, width, 1.0f);

    UIFont *configFont = [UIFont boldSystemFontOfSize:16.0f];
    CGSize configTextSize = [@"Configurar Servidor" sizeWithFont:configFont];
    CGFloat configWidth = configTextSize.width + 32.0f;
    if (configWidth < 190.0f) configWidth = 190.0f;
    CGFloat configHeight = 42.0f;
    self.configButton.frame = CGRectMake(width - 16.0f - configWidth, (headerHeight - configHeight) / 2.0f, configWidth, configHeight);

    CGFloat textMaxWidth = width - configWidth - 56.0f;
    self.titleLabel.frame = CGRectMake(20.0f, 10.0f, textMaxWidth, 32.0f);
    CGSize titleSize = [@"Luna IA" sizeWithFont:self.titleLabel.font];
    self.activityIndicator.frame = CGRectMake(20.0f + titleSize.width + 10.0f, 15.0f, 24.0f, 24.0f);
    self.statusLabel.frame = CGRectMake(20.0f, 42.0f, textMaxWidth, 18.0f);

    CGFloat composerHeight = 68.0f;
    CGFloat composerBottom = height - self.keyboardOverlap;
    self.composerView.frame = CGRectMake(0.0f, composerBottom - composerHeight, width, composerHeight);
    self.composerSeparator.frame = CGRectMake(0.0f, 0.0f, width, 1.0f);

    CGFloat margin = 16.0f;
    CGFloat spacing = 12.0f;
    CGFloat sendWidth = 112.0f;
    CGFloat fieldHeight = 46.0f;
    CGFloat fieldY = (composerHeight - fieldHeight) / 2.0f + 0.5f;
    self.sendButton.frame = CGRectMake(width - margin - sendWidth, fieldY, sendWidth, fieldHeight);
    self.inputField.frame = CGRectMake(margin, fieldY, width - margin - sendWidth - spacing - margin, fieldHeight);

    CGFloat chatTop = headerHeight + 10.0f;
    CGFloat chatBottom = CGRectGetMinY(self.composerView.frame) - 10.0f;
    if (chatBottom - chatTop < 80.0f) {
        chatBottom = chatTop + 80.0f;
    }
    self.chatTextView.frame = CGRectMake(12.0f, chatTop, width - 24.0f, chatBottom - chatTop);
}

- (void)animateLayoutWithKeyboardInfo:(NSDictionary *)info {
    NSTimeInterval duration = [[info objectForKey:UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    UIViewAnimationCurve curve = (UIViewAnimationCurve)[[info objectForKey:UIKeyboardAnimationCurveUserInfoKey] integerValue];
    UIViewAnimationOptions options = (UIViewAnimationOptions)(curve << 16) | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction;
    [UIView animateWithDuration:duration delay:0.0 options:options animations:^{
        [self layoutInterface];
    } completion:nil];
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
    if (overlap < 0.0f) overlap = 0.0f;
    if (overlap > height) overlap = height;
    self.keyboardOverlap = overlap;
    [self animateLayoutWithKeyboardInfo:info];
}

- (void)keyboardWillHide:(NSNotification *)notification {
    self.keyboardOverlap = 0.0f;
    [self animateLayoutWithKeyboardInfo:[notification userInfo]];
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

- (NSString *)configuredServerBaseURL {
    NSString *stored = [[NSUserDefaults standardUserDefaults] stringForKey:kLunaServerURLKey];
    return [self normalizedServerURLString:stored];
}

- (void)updateIdleStatus {
    if (self.sending) {
        return;
    }
    NSString *baseURL = [self configuredServerBaseURL];
    if (baseURL == nil) {
        self.statusLabel.text = @"Configure o servidor para começar";
    } else {
        NSString *display = baseURL;
        NSRange schemeRange = [display rangeOfString:@"://"];
        if (schemeRange.location != NSNotFound) {
            display = [display substringFromIndex:schemeRange.location + schemeRange.length];
        }
        self.statusLabel.text = [@"Servidor: " stringByAppendingString:display];
    }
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
        alertMessage = @"Informe a URL do seu servidor no Render, por exemplo: https://seu-app.onrender.com";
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
        field.placeholder = @"https://seu-app.onrender.com";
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
    NSString *normalized = [self normalizedServerURLString:raw];

    if (normalized == nil) {
        self.pendingConfigText = raw != nil ? raw : @"";
        return;
    }

    [[NSUserDefaults standardUserDefaults] setObject:normalized forKey:kLunaServerURLKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self updateIdleStatus];
}

- (void)alertView:(UIAlertView *)alertView didDismissWithButtonIndex:(NSInteger)buttonIndex {
    if (alertView.tag == kLunaConfigAlertTag && self.pendingConfigText != nil) {
        NSString *raw = self.pendingConfigText;
        self.pendingConfigText = nil;
        [self showConfigAlertWithText:raw message:@"URL inválida. Informe algo como https://seu-app.onrender.com"];
    }
}

#pragma mark - Conversa

- (void)appendTranscriptText:(NSString *)text {
    if ([text length] == 0) {
        return;
    }
    if ([self.transcriptText length] > 0) {
        [self.transcriptText appendString:@"\n\n"];
    }
    [self.transcriptText appendString:text];
    self.chatTextView.text = self.transcriptText;
    [self scrollChatToBottom];
}

- (void)appendNotice:(NSString *)notice {
    if ([notice length] == 0) {
        return;
    }
    [self appendTranscriptText:[@"Aviso: " stringByAppendingString:notice]];
}

- (void)scrollChatToBottom {
    NSUInteger length = [self.chatTextView.text length];
    if (length == 0) {
        return;
    }
    [self.chatTextView scrollRangeToVisible:NSMakeRange(length - 1, 1)];
}

- (void)beginSending {
    self.sending = YES;
    self.sendButton.enabled = NO;
    self.sendButton.alpha = 0.55f;
    self.statusLabel.text = @"Luna está respondendo...";
    [self.activityIndicator startAnimating];
    [UIApplication sharedApplication].networkActivityIndicatorVisible = YES;
}

- (void)endSending {
    self.sending = NO;
    self.sendButton.enabled = YES;
    self.sendButton.alpha = 1.0f;
    [self.activityIndicator stopAnimating];
    [UIApplication sharedApplication].networkActivityIndicatorVisible = NO;
    [self updateIdleStatus];
}

- (void)sendButtonTapped {
    [self sendMessage];
}

- (void)sendMessage {
    if (self.sending) {
        return;
    }
    NSString *message = [self.inputField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([message length] == 0) {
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

    NSString *baseURL = [self configuredServerBaseURL];
    if (baseURL == nil) {
        [self.view endEditing:YES];
        [self showConfigAlertWithText:nil message:@"Configure a URL do servidor para enviar mensagens."];
        return;
    }

    NSURL *url = [NSURL URLWithString:[baseURL stringByAppendingString:@"/chat"]];
    if (url == nil) {
        [self appendNotice:@"A URL configurada é inválida. Toque em Configurar Servidor."];
        return;
    }

    NSDictionary *payload = [NSDictionary dictionaryWithObject:message forKey:@"mensagem"];
    NSError *jsonError = nil;
    NSData *body = [NSJSONSerialization dataWithJSONObject:payload options:0 error:&jsonError];
    if (body == nil) {
        [self appendNotice:@"Não foi possível preparar a mensagem."];
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:120.0];
    [request setHTTPMethod:@"POST"];
    [request setValue:@"application/json; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"LunaIA/1.0" forHTTPHeaderField:@"User-Agent"];
    [request setHTTPBody:body];

    self.inputField.text = @"";
    [self.inputField resignFirstResponder];

    [self appendTranscriptText:[@"Você: " stringByAppendingString:message]];
    [self beginSending];

    self.responseStatusCode = 0;
    self.responseData = [NSMutableData data];
    self.connection = [[NSURLConnection alloc] initWithRequest:request delegate:self];
    if (self.connection == nil) {
        self.responseData = nil;
        [self endSending];
        [self appendNotice:@"Não foi possível iniciar a conexão com o servidor."];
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
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        self.responseStatusCode = [(NSHTTPURLResponse *)response statusCode];
    }
    [self.responseData setLength:0];
}

- (void)connection:(NSURLConnection *)connection didReceiveData:(NSData *)data {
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

    if (statusCode >= 200 && statusCode < 300 && [resposta length] > 0) {
        [self appendTranscriptText:[@"Luna: " stringByAppendingString:resposta]];
        return;
    }

    if ([erro length] > 0) {
        [self appendNotice:erro];
    } else if (statusCode == 404) {
        [self appendNotice:@"Servidor não encontrado (HTTP 404). Verifique a URL configurada."];
    } else if (statusCode >= 400) {
        [self appendNotice:[NSString stringWithFormat:@"O servidor respondeu com erro (HTTP %ld). Tente novamente.", (long)statusCode]];
    } else if ([resposta length] == 0) {
        [self appendNotice:@"O servidor enviou uma resposta inválida."];
    } else {
        [self appendNotice:@"Não consegui responder agora. Tente novamente."];
    }
}

- (void)connectionDidFinishLoading:(NSURLConnection *)connection {
    NSData *data = self.responseData;
    NSInteger statusCode = self.responseStatusCode;
    self.connection = nil;
    self.responseData = nil;
    [self endSending];
    [self handleResponseData:data statusCode:statusCode];
}

- (void)connection:(NSURLConnection *)connection didFailWithError:(NSError *)error {
    self.connection = nil;
    self.responseData = nil;
    [self endSending];

    NSInteger code = [error code];
    NSString *message = nil;
    if (code == NSURLErrorTimedOut) {
        message = @"Tempo esgotado. O servidor pode estar iniciando; tente novamente.";
    } else if (code == NSURLErrorNotConnectedToInternet || code == NSURLErrorNetworkConnectionLost) {
        message = @"Sem conexão com a internet. Verifique a rede do iPad e tente novamente.";
    } else if (code == NSURLErrorCannotFindHost || code == NSURLErrorCannotConnectToHost) {
        message = @"Não foi possível conectar ao servidor. Verifique a URL configurada e a internet.";
    } else if (code == NSURLErrorSecureConnectionFailed || code == NSURLErrorServerCertificateUntrusted || code == NSURLErrorServerCertificateHasBadDate || code == NSURLErrorServerCertificateNotYetValid || code == NSURLErrorServerCertificateHasUnknownRoot) {
        message = @"Falha na conexão segura. Verifique a URL (use https://) e a compatibilidade TLS do servidor.";
    } else {
        message = @"Não foi possível conectar ao servidor. Verifique a URL configurada e tente novamente.";
    }
    [self appendNotice:message];
}

@end
