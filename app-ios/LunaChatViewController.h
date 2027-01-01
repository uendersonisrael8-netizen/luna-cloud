#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>

@class LunaVoiceClient;

@interface LunaChatViewController : UIViewController

// Propriedades principais (usar retain para compatibilidade iOS 7)
@property (nonatomic, retain) UIView *headerView;
@property (nonatomic, retain) UIButton *composeButton;
@property (nonatomic, retain) UILabel *titleLabel;
@property (nonatomic, retain) UILabel *connectionLabel;
@property (nonatomic, retain) UIButton *configButton;
@property (nonatomic, retain) UIView *headerSeparator;
@property (nonatomic, retain) UITableView *tableView;
@property (nonatomic, retain) UIView *composerView;
@property (nonatomic, retain) UIView *composerSeparator;
@property (nonatomic, retain) UIView *inputPillView;
@property (nonatomic, retain) UITextField *inputField;
@property (nonatomic, retain) UIButton *sendButton;
@property (nonatomic, retain) UIButton *microphoneButton;
@property (nonatomic, retain) UIView *voicePanelView;
@property (nonatomic, retain) UILabel *voiceTranscriptLabel;
@property (nonatomic, retain) UIButton *voiceEndButton;
@property (nonatomic, retain) UIActivityIndicatorView *voiceSpinner;

// Navegador proprio (modo leitura) para iOS 7
@property (nonatomic, retain) UIWebView *browserWebView;
@property (nonatomic, retain) UIView *browserContainerView;
@property (nonatomic, assign) BOOL browserVisible;

// Player nativo de video para iOS 7
@property (nonatomic, retain) MPMoviePlayerController *videoPlayer;
@property (nonatomic, assign) BOOL videoPlayerReady;
@property (nonatomic, copy) NSString *ultimoLinkBusca;

@end