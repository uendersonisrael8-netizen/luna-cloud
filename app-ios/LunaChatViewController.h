#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>

@class LunaVoiceClient;

@interface LunaChatViewController : UIViewController

// Propriedades principais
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
@property (nonatomic, strong) UIButton *sendButton;
@property (nonatomic, strong) UIButton *microphoneButton;
@property (nonatomic, strong) UIView *voicePanelView;
@property (nonatomic, strong) UILabel *voiceTranscriptLabel;
@property (nonatomic, strong) UIButton *voiceEndButton;
@property (nonatomic, strong) UIActivityIndicatorView *voiceSpinner;

// Navegador proprio (modo leitura) para iOS 7
@property (nonatomic, strong) UIWebView *browserWebView;
@property (nonatomic, strong) UIView *browserContainerView;
@property (nonatomic, assign) BOOL browserVisible;

// Player nativo de video para iOS 7
@property (nonatomic, strong) MPMoviePlayerController *videoPlayer;
@property (nonatomic, assign) BOOL videoPlayerReady;
@property (nonatomic, copy) NSString *ultimoLinkBusca;

@end