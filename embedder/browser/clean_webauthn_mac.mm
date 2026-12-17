#include "traceshield/browser/clean_webauthn_mac.h"

#import <Cocoa/Cocoa.h>
#import <CoreImage/CoreImage.h>
#include <Security/Security.h>

#include <array>
#include <utility>

#include "base/apple/foundation_util.h"
#include "base/apple/owned_objc.h"
#include "base/apple/scoped_cftyperef.h"
#include "base/base64.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/storage_partition.h"
#include "content/public/browser/web_contents.h"
#include "crypto/random.h"
#include "device/fido/authenticator_get_assertion_response.h"
#include "device/fido/cable/v2_handshake.h"
#include "device/fido/fido_authenticator.h"
#include "device/fido/fido_discovery_factory.h"
#include "device/fido/pin.h"
#include "device/fido/public/fido_types.h"
#include "device/fido/public/public_key_credential_user_entity.h"
#include "traceshield/browser/clean_window.h"

namespace {

NSImage* GenerateQRCodeImage(NSString* payload, CGFloat size) {
  if (payload.length == 0) {
    return nil;
  }
  NSData* data = [payload dataUsingEncoding:NSUTF8StringEncoding];
  CIFilter* filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
  if (!filter) {
    return nil;
  }
  [filter setValue:data forKey:@"inputMessage"];
  [filter setValue:@"M" forKey:@"inputCorrectionLevel"];
  CIImage* ci_image = filter.outputImage;
  if (!ci_image) {
    return nil;
  }

  CGRect extent = CGRectIntegral(ci_image.extent);
  if (extent.size.width <= 0 || extent.size.height <= 0) {
    return nil;
  }
  CGFloat scale = size / extent.size.width;
  CIImage* scaled = [[ci_image imageBySamplingNearest]
      imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
  CIContext* context = [CIContext contextWithOptions:nil];
  CGImageRef cg_image =
      [context createCGImage:scaled fromRect:CGRectMake(0, 0, size, size)];
  if (!cg_image) {
    return nil;
  }
  NSImage* image = [[NSImage alloc] initWithCGImage:cg_image
                                               size:NSMakeSize(size, size)];
  CGImageRelease(cg_image);
  return image;
}

std::optional<std::string> GetFirstKeychainAccessGroupEntitlement() {
  base::apple::ScopedCFTypeRef<SecTaskRef> task(SecTaskCreateFromSelf(nullptr));
  if (!task) {
    return std::nullopt;
  }
  base::apple::ScopedCFTypeRef<CFTypeRef> val(SecTaskCopyValueForEntitlement(
      task.get(), CFSTR("keychain-access-groups"), nullptr));
  if (!val || CFGetTypeID(val.get()) != CFArrayGetTypeID()) {
    return std::nullopt;
  }
  CFArrayRef groups = static_cast<CFArrayRef>(val.get());
  if (CFArrayGetCount(groups) == 0) {
    return std::nullopt;
  }
  CFTypeRef first = CFArrayGetValueAtIndex(groups, 0);
  if (!first || CFGetTypeID(first) != CFStringGetTypeID()) {
    return std::nullopt;
  }
  return base::SysCFStringRefToUTF8(static_cast<CFStringRef>(first));
}

std::string LoadOrCreateMetadataSecret(content::BrowserContext* context) {
  if (!context || context->IsOffTheRecord()) {
    std::array<uint8_t, 32> random_bytes;
    crypto::RandBytes(random_bytes);
    return base::Base64Encode(random_bytes);
  }
  base::FilePath secret_path =
      context->GetPath().Append("webauthn_metadata_secret");
  std::string existing;
  if (base::ReadFileToString(secret_path, &existing) &&
      existing.size() >= 32) {
    return existing;
  }
  std::array<uint8_t, 32> random_bytes;
  crypto::RandBytes(random_bytes);
  std::string encoded = base::Base64Encode(random_bytes);
  base::WriteFile(secret_path, encoded);
  return encoded;
}

NSWindow* HostWindowForRFH(content::RenderFrameHost* rfh) {
  if (!rfh) {
    return nil;
  }
  if (content::WebContents* wc =
          content::WebContents::FromRenderFrameHost(rfh)) {
    NSView* view = wc->GetNativeView().GetNativeNSView();
    if (view && view.window) {
      return view.window;
    }
  }
  return nil;
}

network::mojom::NetworkContext* GetNetworkContextForRFH(
    content::GlobalRenderFrameHostId rfh_id) {
  content::RenderFrameHost* rfh = content::RenderFrameHost::FromID(rfh_id);
  if (!rfh || !rfh->GetStoragePartition()) {
    return nullptr;
  }
  return rfh->GetStoragePartition()->GetNetworkContext();
}

}  // namespace

@interface CleanPasskeySheetController : NSObject <NSTextFieldDelegate>
- (instancetype)initWithDelegate:
                    (clean_engine::CleanAuthenticatorRequestDelegate*)delegate
                           title:(NSString*)title
                            rpId:(NSString*)rpId
                           qrUrl:(NSString*)qrUrl;
- (void)presentOnWindow:(NSWindow*)window;
- (void)dismiss;
- (void)setStatusText:(NSString*)text;
- (void)setShowBluetoothPowerButton:(BOOL)show;
- (void)setPlatformAuthenticatorLabel:(NSString*)label;
- (void)showPINPrompt:(NSString*)prompt;
- (void)hidePINPrompt;
- (void)showAccountChooser:(NSArray<NSString*>*)accounts;
@end

@implementation CleanPasskeySheetController {
  clean_engine::CleanAuthenticatorRequestDelegate* _delegate;
  NSPanel* _panel;
  __weak NSWindow* _parentWindow;
  NSTextField* _titleLabel;
  NSTextField* _subtitleLabel;
  NSView* _qrCardView;
  NSImageView* _qrImageView;
  NSTextField* _instructionsLabel;
  NSTextField* _statusLabel;
  NSButton* _platformButton;
  NSButton* _bluetoothButton;
  NSView* _pinContainer;
  NSTextField* _pinPromptLabel;
  NSSecureTextField* _pinField;
  NSView* _accountContainer;
  NSStackView* _accountStack;
  NSButton* _cancelButton;
}

- (instancetype)initWithDelegate:
                    (clean_engine::CleanAuthenticatorRequestDelegate*)delegate
                           title:(NSString*)title
                            rpId:(NSString*)rpId
                           qrUrl:(NSString*)qrUrl {
  if ((self = [super init])) {
    _delegate = delegate;

    constexpr CGFloat kWidth = 380.0;
    constexpr CGFloat kHeight = 430.0;
    _panel = [[NSPanel alloc]
        initWithContentRect:NSMakeRect(0, 0, kWidth, kHeight)
                  styleMask:(NSWindowStyleMaskTitled |
                             NSWindowStyleMaskUtilityWindow)
                    backing:NSBackingStoreBuffered
                      defer:NO];
    _panel.title = @"TraceShield Passkey";
    _panel.releasedWhenClosed = NO;

    NSView* root = _panel.contentView;

    _titleLabel = [NSTextField labelWithString:title];
    _titleLabel.font = [NSFont boldSystemFontOfSize:16];
    _titleLabel.alignment = NSTextAlignmentCenter;
    _titleLabel.frame = NSMakeRect(20, kHeight - 42, kWidth - 40, 24);
    [root addSubview:_titleLabel];

    _subtitleLabel = [NSTextField labelWithString:rpId ?: @""];
    _subtitleLabel.font = [NSFont systemFontOfSize:12];
    _subtitleLabel.textColor = [NSColor secondaryLabelColor];
    _subtitleLabel.alignment = NSTextAlignmentCenter;
    _subtitleLabel.frame = NSMakeRect(20, kHeight - 62, kWidth - 40, 18);
    [root addSubview:_subtitleLabel];

    // White padded card so phone cameras reliably scan in Dark Mode.
    constexpr CGFloat kCardSize = 204.0;
    constexpr CGFloat kQRSize = 180.0;
    _qrCardView = [[NSView alloc]
        initWithFrame:NSMakeRect((kWidth - kCardSize) / 2.0, kHeight - 280,
                                 kCardSize, kCardSize)];
    _qrCardView.wantsLayer = YES;
    _qrCardView.layer.backgroundColor = NSColor.whiteColor.CGColor;
    _qrCardView.layer.cornerRadius = 12.0;
    [root addSubview:_qrCardView];

    _qrImageView = [[NSImageView alloc]
        initWithFrame:NSMakeRect((kCardSize - kQRSize) / 2.0,
                                 (kCardSize - kQRSize) / 2.0, kQRSize,
                                 kQRSize)];
    _qrImageView.imageScaling = NSImageScaleProportionallyUpOrDown;
    _qrImageView.image = GenerateQRCodeImage(qrUrl, kQRSize * 2.0);
    [_qrCardView addSubview:_qrImageView];

    _instructionsLabel = [NSTextField
        wrappingLabelWithString:
            @"Scan this QR code with your iPhone or Android camera to sign in "
            @"with a passkey, or insert & touch a USB security key."];
    _instructionsLabel.font = [NSFont systemFontOfSize:12];
    _instructionsLabel.alignment = NSTextAlignmentCenter;
    _instructionsLabel.frame = NSMakeRect(24, kHeight - 332, kWidth - 48, 42);
    [root addSubview:_instructionsLabel];

    _statusLabel = [NSTextField wrappingLabelWithString:@"Preparing…"];
    _statusLabel.font = [NSFont systemFontOfSize:11];
    _statusLabel.textColor = [NSColor secondaryLabelColor];
    _statusLabel.alignment = NSTextAlignmentCenter;
    _statusLabel.frame = NSMakeRect(24, kHeight - 376, kWidth - 48, 38);
    [root addSubview:_statusLabel];

    // Hidden by default: Touch ID / iCloud Keychain button if entitled.
    _platformButton =
        [NSButton buttonWithTitle:@"Use Mac Passkey"
                           target:self
                           action:@selector(onPlatformButton:)];
    _platformButton.bezelStyle = NSBezelStyleRounded;
    _platformButton.frame = NSMakeRect(20, 14, 150, 28);
    _platformButton.hidden = YES;
    [root addSubview:_platformButton];

    // Hidden by default: Turn On Bluetooth button.
    _bluetoothButton =
        [NSButton buttonWithTitle:@"Turn On Bluetooth"
                           target:self
                           action:@selector(onBluetoothPowerButton:)];
    _bluetoothButton.bezelStyle = NSBezelStyleRounded;
    _bluetoothButton.frame = NSMakeRect(20, 14, 150, 28);
    _bluetoothButton.hidden = YES;
    [root addSubview:_bluetoothButton];

    _cancelButton = [NSButton buttonWithTitle:@"Cancel"
                                       target:self
                                       action:@selector(onCancel:)];
    _cancelButton.bezelStyle = NSBezelStyleRounded;
    _cancelButton.keyEquivalent = @"\033";  // Esc
    _cancelButton.frame = NSMakeRect(kWidth - 104, 14, 84, 28);
    [root addSubview:_cancelButton];

    // Inline PIN entry overlay (hidden until CollectPIN).
    _pinContainer =
        [[NSView alloc] initWithFrame:NSMakeRect(20, 54, kWidth - 40, 290)];
    _pinContainer.hidden = YES;
    [root addSubview:_pinContainer];

    _pinPromptLabel =
        [NSTextField wrappingLabelWithString:@"Enter your security key PIN:"];
    _pinPromptLabel.font = [NSFont systemFontOfSize:13];
    _pinPromptLabel.alignment = NSTextAlignmentCenter;
    _pinPromptLabel.frame = NSMakeRect(10, 180, kWidth - 60, 56);
    [_pinContainer addSubview:_pinPromptLabel];

    _pinField = [[NSSecureTextField alloc]
        initWithFrame:NSMakeRect(50, 134, kWidth - 140, 26)];
    _pinField.placeholderString = @"Security key PIN";
    _pinField.target = self;
    _pinField.action = @selector(onSubmitPIN:);
    [_pinContainer addSubview:_pinField];

    NSButton* pinSubmit = [NSButton buttonWithTitle:@"Continue"
                                             target:self
                                             action:@selector(onSubmitPIN:)];
    pinSubmit.bezelStyle = NSBezelStyleRounded;
    pinSubmit.keyEquivalent = @"\r";
    pinSubmit.frame = NSMakeRect((kWidth - 40 - 110) / 2.0, 90, 110, 28);
    [_pinContainer addSubview:pinSubmit];

    // Inline account chooser overlay (hidden until SelectAccount).
    _accountContainer =
        [[NSView alloc] initWithFrame:NSMakeRect(20, 54, kWidth - 40, 290)];
    _accountContainer.hidden = YES;
    [root addSubview:_accountContainer];

    NSTextField* acctHeader =
        [NSTextField labelWithString:@"Choose an account to continue:"];
    acctHeader.font = [NSFont boldSystemFontOfSize:13];
    acctHeader.alignment = NSTextAlignmentCenter;
    acctHeader.frame = NSMakeRect(0, 256, kWidth - 40, 22);
    [_accountContainer addSubview:acctHeader];

    _accountStack = [[NSStackView alloc]
        initWithFrame:NSMakeRect(10, 12, kWidth - 60, 234)];
    _accountStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    _accountStack.alignment = NSLayoutAttributeCenterX;
    _accountStack.spacing = 8.0;
    [_accountContainer addSubview:_accountStack];
  }
  return self;
}

- (void)presentOnWindow:(NSWindow*)window {
  if (!window || _parentWindow) {
    return;
  }
  _parentWindow = window;
  [window beginSheet:_panel completionHandler:nil];
}

- (void)dismiss {
  _delegate = nullptr;
  NSWindow* parent = _parentWindow;
  _parentWindow = nil;
  if (parent && _panel) {
    [parent endSheet:_panel];
  }
  [_panel orderOut:nil];
}

- (void)setStatusText:(NSString*)text {
  _statusLabel.stringValue = text ?: @"";
}

- (void)setShowBluetoothPowerButton:(BOOL)show {
  _bluetoothButton.hidden = !show || !_platformButton.hidden;
}

- (void)setPlatformAuthenticatorLabel:(NSString*)label {
  if (label.length > 0) {
    _platformButton.title = label;
    _platformButton.hidden = NO;
    _bluetoothButton.hidden = YES;
  } else {
    _platformButton.hidden = YES;
  }
}

- (void)showPINPrompt:(NSString*)prompt {
  _qrCardView.hidden = YES;
  _instructionsLabel.hidden = YES;
  _accountContainer.hidden = YES;
  _pinPromptLabel.stringValue = prompt ?: @"Enter your security key PIN:";
  _pinField.stringValue = @"";
  _pinContainer.hidden = NO;
  [_panel makeFirstResponder:_pinField];
}

- (void)hidePINPrompt {
  _pinContainer.hidden = YES;
  _qrCardView.hidden = NO;
  _instructionsLabel.hidden = NO;
}

- (void)showAccountChooser:(NSArray<NSString*>*)accounts {
  _qrCardView.hidden = YES;
  _instructionsLabel.hidden = YES;
  _pinContainer.hidden = YES;
  for (NSView* view in [_accountStack.arrangedSubviews copy]) {
    [_accountStack removeArrangedSubview:view];
    [view removeFromSuperview];
  }
  [accounts enumerateObjectsUsingBlock:^(NSString* title, NSUInteger idx,
                                         BOOL* stop) {
    NSButton* btn = [NSButton buttonWithTitle:title
                                       target:self
                                       action:@selector(onSelectAccount:)];
    btn.bezelStyle = NSBezelStyleRounded;
    btn.tag = static_cast<NSInteger>(idx);
    [_accountStack addArrangedSubview:btn];
  }];
  _accountContainer.hidden = NO;
}

- (void)onCancel:(id)sender {
  auto* delegate = _delegate;
  [self dismiss];
  if (delegate) {
    delegate->OnUserCancelled();
  }
}

- (void)onBluetoothPowerButton:(id)sender {
  if (_delegate) {
    _delegate->OnUserRequestedBluetoothPowerOn();
  }
}

- (void)onPlatformButton:(id)sender {
  if (_delegate) {
    _delegate->OnUserSelectedPlatformAuthenticator();
  }
}

- (void)onSubmitPIN:(id)sender {
  NSString* pin = _pinField.stringValue ?: @"";
  if (pin.length == 0) {
    return;
  }
  [self hidePINPrompt];
  if (_delegate) {
    _delegate->OnUserSubmittedPIN(base::SysNSStringToUTF16(pin));
  }
}

- (void)onSelectAccount:(NSButton*)sender {
  size_t index = static_cast<size_t>(sender.tag);
  if (_delegate) {
    _delegate->OnUserSelectedAccount(index);
  }
}

@end

namespace clean_engine {

// --- CleanWebAuthenticationDelegate ---

CleanWebAuthenticationDelegate::CleanWebAuthenticationDelegate() = default;
CleanWebAuthenticationDelegate::~CleanWebAuthenticationDelegate() = default;

bool CleanWebAuthenticationDelegate::SupportsResidentKeys(
    content::RenderFrameHost* render_frame_host) {
  return true;
}

bool CleanWebAuthenticationDelegate::IsFocused(
    content::WebContents* web_contents) {
  if (!web_contents) {
    return false;
  }
  CleanWindow* active = CleanWindow::ActiveWindow();
  if (!active || active->web_contents() != web_contents) {
    return false;
  }
  NSView* view = web_contents->GetNativeView().GetNativeNSView();
  return view && view.window && view.window.isKeyWindow;
}

std::optional<content::WebAuthenticationDelegate::TouchIdAuthenticatorConfig>
CleanWebAuthenticationDelegate::GetTouchIdAuthenticatorConfig(
    content::BrowserContext* browser_context) {
  auto group = GetFirstKeychainAccessGroupEntitlement();
  if (!group.has_value() || group->empty()) {
    return std::nullopt;
  }
  return TouchIdAuthenticatorConfig{
      .keychain_access_group = std::move(*group),
      .metadata_secret = LoadOrCreateMetadataSecret(browser_context),
  };
}

// --- CleanAuthenticatorRequestDelegate ---

CleanAuthenticatorRequestDelegate::CleanAuthenticatorRequestDelegate(
    content::RenderFrameHost* render_frame_host)
    : render_frame_host_id_(render_frame_host->GetGlobalId()) {}

CleanAuthenticatorRequestDelegate::~CleanAuthenticatorRequestDelegate() {
  DismissSheet();
}

content::RenderFrameHost* CleanAuthenticatorRequestDelegate::GetRenderFrameHost()
    const {
  return content::RenderFrameHost::FromID(render_frame_host_id_);
}

void CleanAuthenticatorRequestDelegate::SetRelyingPartyId(
    const std::string& rp_id) {
  rp_id_ = rp_id;
}

void CleanAuthenticatorRequestDelegate::SetUIPresentation(
    UIPresentation ui_presentation) {
  ui_presentation_ = ui_presentation;
}

void CleanAuthenticatorRequestDelegate::OnTransactionSuccessful(
    RequestSource request_source,
    device::FidoRequestType request_type,
    device::AuthenticatorType authenticator_type) {
  DismissSheet();
}

void CleanAuthenticatorRequestDelegate::OnTransactionFailed(
    std::optional<device::AuthenticatorType> authenticator_type,
    InterestingFailureReason reason) {
  DismissSheet();
}

void CleanAuthenticatorRequestDelegate::RegisterActionCallbacks(
    base::OnceClosure cancel_callback,
    base::OnceClosure immediate_not_found_callback,
    base::RepeatingClosure start_over_callback,
    AccountPreselectedCallback account_preselected_callback,
    PasswordSelectedCallback password_selected_callback,
    device::FidoRequestHandlerBase::RequestCallback request_callback,
    base::OnceClosure cancel_ui_timeout_callback,
    base::RepeatingClosure bluetooth_adapter_power_on_callback,
    base::RepeatingCallback<
        void(device::FidoRequestHandlerBase::BlePermissionCallback)>
        request_ble_permission_callback) {
  cancel_callback_ = std::move(cancel_callback);
  immediate_not_found_callback_ = std::move(immediate_not_found_callback);
  request_callback_ = std::move(request_callback);
  bluetooth_adapter_power_on_callback_ =
      std::move(bluetooth_adapter_power_on_callback);
  request_ble_permission_callback_ =
      std::move(request_ble_permission_callback);
}

void CleanAuthenticatorRequestDelegate::ConfigureDiscoveries(
    const url::Origin& origin,
    const std::string& rp_id,
    RequestSource request_source,
    device::FidoRequestType request_type,
    std::optional<device::ResidentKeyRequirement> resident_key_requirement,
    device::UserVerificationRequirement user_verification_requirement,
    bool cmtg_key_requested,
    std::optional<std::string_view> user_name,
    bool is_enclave_authenticator_available,
    device::FidoDiscoveryFactory* fido_discovery_factory) {
  request_type_ = request_type;
  if (!fido_discovery_factory || ui_presentation_ != UIPresentation::kModal) {
    return;
  }

  // Generate ephemeral caBLE v2 / Hybrid QR key so iPhone & Android passkeys
  // work over Bluetooth + end-to-end encrypted relay without special Apple
  // browser entitlements.
  std::array<uint8_t, device::cablev2::kQRKeySize> qr_key;
  crypto::RandBytes(qr_key);
  qr_url_ = device::cablev2::qr::Encode(qr_key, request_type);

  fido_discovery_factory->set_cable_data(
      request_type, qr_key,
      base::BindRepeating(&GetNetworkContextForRFH, render_frame_host_id_));
  fido_discovery_factory->set_cable_event_callback(
      base::BindRepeating(&CleanAuthenticatorRequestDelegate::OnCableEvent,
                          weak_factory_.GetWeakPtr()));

  if (NSWindow* window = HostWindowForRFH(GetRenderFrameHost())) {
    fido_discovery_factory->set_nswindow(base::apple::WeakNSWindow(window));
  }
}

void CleanAuthenticatorRequestDelegate::StartObserving(
    device::FidoRequestHandlerBase* request_handler) {
  request_handler_observation_.Observe(request_handler);
}

void CleanAuthenticatorRequestDelegate::StopObserving(
    device::FidoRequestHandlerBase* request_handler) {
  request_handler_observation_.Reset();
}

void CleanAuthenticatorRequestDelegate::OnTransportAvailabilityEnumerated(
    device::FidoRequestHandlerBase::TransportAvailabilityInfo data) {
  if (ui_presentation_ == UIPresentation::kModalImmediate) {
    if (immediate_not_found_callback_) {
      std::move(immediate_not_found_callback_).Run();
    }
    return;
  }
  if (ui_presentation_ != UIPresentation::kModal) {
    return;
  }

  can_power_on_ble_adapter_ = data.can_power_on_ble_adapter;
  ble_status_ = data.ble_status;

  ShowSheetIfNeeded();
  UpdateBleStatusUI(ble_status_);

  if (ble_status_ ==
          device::FidoRequestHandlerBase::BleStatus::kPendingPermissionRequest &&
      request_ble_permission_callback_) {
    request_ble_permission_callback_.Run(base::BindOnce(
        &CleanAuthenticatorRequestDelegate::OnBleStatusKnown,
        weak_factory_.GetWeakPtr()));
  }
}

bool CleanAuthenticatorRequestDelegate::EmbedderControlsAuthenticatorDispatch(
    const device::FidoAuthenticator& authenticator) {
  // Auto-dispatch to USB security keys and QR-connected phones immediately.
  // Hold platform authenticators behind a sheet button so dialogs don't clash.
  const auto type = authenticator.GetType();
  return type == device::AuthenticatorType::kTouchID ||
         type == device::AuthenticatorType::kICloudKeychain;
}

void CleanAuthenticatorRequestDelegate::BluetoothAdapterStatusChanged(
    device::FidoRequestHandlerBase::BleStatus ble_status) {
  ble_status_ = ble_status;
  UpdateBleStatusUI(ble_status_);
}

void CleanAuthenticatorRequestDelegate::FidoAuthenticatorAdded(
    const device::FidoAuthenticator& authenticator) {
  const auto type = authenticator.GetType();
  if (type == device::AuthenticatorType::kICloudKeychain) {
    platform_authenticator_id_ = authenticator.GetId();
    platform_authenticator_label_ = "Use Apple Passwords";
    if (sheet_controller_) {
      [sheet_controller_
          setPlatformAuthenticatorLabel:base::SysUTF8ToNSString(
                                            platform_authenticator_label_)];
    }
  } else if (type == device::AuthenticatorType::kTouchID &&
             !platform_authenticator_id_.has_value()) {
    platform_authenticator_id_ = authenticator.GetId();
    platform_authenticator_label_ = "Use Touch ID";
    if (sheet_controller_) {
      [sheet_controller_
          setPlatformAuthenticatorLabel:base::SysUTF8ToNSString(
                                            platform_authenticator_label_)];
    }
  }
}

void CleanAuthenticatorRequestDelegate::FidoAuthenticatorRemoved(
    std::string_view device_id) {
  if (platform_authenticator_id_.has_value() &&
      *platform_authenticator_id_ == device_id) {
    platform_authenticator_id_.reset();
    platform_authenticator_label_.clear();
    if (sheet_controller_) {
      [sheet_controller_ setPlatformAuthenticatorLabel:nil];
    }
  }
}

bool CleanAuthenticatorRequestDelegate::SupportsPIN() const {
  return ui_presentation_ == UIPresentation::kModal;
}

void CleanAuthenticatorRequestDelegate::CollectPIN(
    CollectPINOptions options,
    base::OnceCallback<void(std::u16string)> provide_pin_cb) {
  provide_pin_cb_ = std::move(provide_pin_cb);
  ShowSheetIfNeeded();

  NSString* prompt = @"Enter your security key PIN:";
  if (options.error == device::pin::PINEntryError::kWrongPIN) {
    prompt = [NSString
        stringWithFormat:@"Incorrect PIN (%d attempt%@ remaining). Try again:",
                         options.attempts, options.attempts == 1 ? @"" : @"s"];
  } else if (options.reason == device::pin::PINEntryReason::kSet) {
    prompt = [NSString
        stringWithFormat:@"Create a PIN (at least %u characters):",
                         options.min_pin_length];
  } else if (options.error == device::pin::PINEntryError::kTooShort) {
    prompt = [NSString
        stringWithFormat:@"PIN must be at least %u characters:",
                         options.min_pin_length];
  }
  [sheet_controller_ showPINPrompt:prompt];
}

void CleanAuthenticatorRequestDelegate::FinishCollectToken() {
  if (sheet_controller_) {
    [sheet_controller_ hidePINPrompt];
    [sheet_controller_ setStatusText:@"Touch your security key to continue…"];
  }
}

void CleanAuthenticatorRequestDelegate::SelectAccount(
    std::vector<device::AuthenticatorGetAssertionResponse> responses,
    base::OnceCallback<void(device::AuthenticatorGetAssertionResponse)>
        callback) {
  if (responses.empty()) {
    OnUserCancelled();
    return;
  }
  if (responses.size() == 1) {
    std::move(callback).Run(std::move(responses[0]));
    return;
  }

  pending_account_responses_ = std::move(responses);
  select_account_cb_ = std::move(callback);
  ShowSheetIfNeeded();

  NSMutableArray<NSString*>* labels =
      [NSMutableArray arrayWithCapacity:pending_account_responses_.size()];
  for (size_t i = 0; i < pending_account_responses_.size(); ++i) {
    const auto& resp = pending_account_responses_[i];
    std::string label;
    if (resp.user_entity.has_value()) {
      if (resp.user_entity->name.has_value() &&
          !resp.user_entity->name->empty()) {
        label = *resp.user_entity->name;
      } else if (resp.user_entity->display_name.has_value() &&
                 !resp.user_entity->display_name->empty()) {
        label = *resp.user_entity->display_name;
      }
    }
    if (label.empty()) {
      label = "Account " + std::to_string(i + 1);
    }
    [labels addObject:base::SysUTF8ToNSString(label)];
  }
  [sheet_controller_ showAccountChooser:labels];
}

void CleanAuthenticatorRequestDelegate::OnCableEvent(
    device::cablev2::Event event) {
  if (!sheet_controller_) {
    return;
  }
  switch (event) {
    case device::cablev2::Event::kPhoneConnected:
      [sheet_controller_ setStatusText:@"Phone detected, connecting…"];
      break;
    case device::cablev2::Event::kBLEAdvertReceived:
      [sheet_controller_ setStatusText:@"Connecting to your phone…"];
      break;
    case device::cablev2::Event::kReady:
      [sheet_controller_
          setStatusText:@"Complete verification on your phone…"];
      break;
  }
}

void CleanAuthenticatorRequestDelegate::OnBleStatusKnown(
    device::FidoRequestHandlerBase::BleStatus ble_status) {
  ble_status_ = ble_status;
  UpdateBleStatusUI(ble_status_);
}

void CleanAuthenticatorRequestDelegate::UpdateBleStatusUI(
    device::FidoRequestHandlerBase::BleStatus ble_status) {
  if (!sheet_controller_) {
    return;
  }
  switch (ble_status) {
    case device::FidoRequestHandlerBase::BleStatus::kOn:
      [sheet_controller_ setShowBluetoothPowerButton:NO];
      [sheet_controller_
          setStatusText:@"Bluetooth ready — scan QR code or touch security key."];
      break;
    case device::FidoRequestHandlerBase::BleStatus::kOff:
      [sheet_controller_ setShowBluetoothPowerButton:can_power_on_ble_adapter_];
      [sheet_controller_
          setStatusText:@"Turn on Bluetooth to use a phone passkey, or insert "
                        @"a USB security key."];
      break;
    case device::FidoRequestHandlerBase::BleStatus::kPendingPermissionRequest:
      [sheet_controller_ setShowBluetoothPowerButton:NO];
      [sheet_controller_
          setStatusText:@"Allow Bluetooth permission in the macOS prompt to "
                        @"scan with your phone…"];
      break;
    case device::FidoRequestHandlerBase::BleStatus::kPermissionDenied:
      [sheet_controller_ setShowBluetoothPowerButton:NO];
      [sheet_controller_
          setStatusText:@"Bluetooth permission denied. Enable TraceShield in "
                        @"System Settings → Privacy & Security → Bluetooth "
                        @"(or use a USB security key)."];
      break;
  }
}

void CleanAuthenticatorRequestDelegate::ShowSheetIfNeeded() {
  if (sheet_controller_) {
    return;
  }
  NSWindow* window = HostWindowForRFH(GetRenderFrameHost());
  if (!window) {
    return;
  }
  NSString* title =
      (request_type_ == device::FidoRequestType::kMakeCredential)
          ? @"Create a passkey"
          : @"Sign in with a passkey";
  sheet_controller_ = [[CleanPasskeySheetController alloc]
      initWithDelegate:this
                 title:title
                  rpId:base::SysUTF8ToNSString(rp_id_)
                 qrUrl:base::SysUTF8ToNSString(qr_url_)];
  if (platform_authenticator_id_.has_value()) {
    [sheet_controller_
        setPlatformAuthenticatorLabel:base::SysUTF8ToNSString(
                                          platform_authenticator_label_)];
  }
  [sheet_controller_ presentOnWindow:window];
}

void CleanAuthenticatorRequestDelegate::DismissSheet() {
  if (sheet_controller_) {
    [sheet_controller_ dismiss];
    sheet_controller_ = nil;
  }
}

void CleanAuthenticatorRequestDelegate::OnUserCancelled() {
  sheet_controller_ = nil;
  if (cancel_callback_) {
    std::move(cancel_callback_).Run();
  }
}

void CleanAuthenticatorRequestDelegate::OnUserRequestedBluetoothPowerOn() {
  if (bluetooth_adapter_power_on_callback_) {
    bluetooth_adapter_power_on_callback_.Run();
  }
}

void CleanAuthenticatorRequestDelegate::OnUserSelectedPlatformAuthenticator() {
  if (platform_authenticator_id_.has_value() && request_callback_) {
    request_callback_.Run(*platform_authenticator_id_);
  }
}

void CleanAuthenticatorRequestDelegate::OnUserSubmittedPIN(
    const std::u16string& pin) {
  if (provide_pin_cb_) {
    std::move(provide_pin_cb_).Run(pin);
  }
}

void CleanAuthenticatorRequestDelegate::OnUserSelectedAccount(size_t index) {
  if (select_account_cb_ && index < pending_account_responses_.size()) {
    auto chosen = std::move(pending_account_responses_[index]);
    pending_account_responses_.clear();
    std::move(select_account_cb_).Run(std::move(chosen));
  }
}

}  // namespace clean_engine
