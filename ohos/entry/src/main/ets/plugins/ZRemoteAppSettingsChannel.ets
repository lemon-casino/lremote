import { MethodChannel, MethodCallHandler, MethodCall, MethodResult, BinaryMessenger } from '@ohos/flutter_ohos';
import Want from '@ohos.app.ability.Want';
import common from '@ohos.app.ability.common';
import { BusinessError } from '@ohos.base';
import fs from '@ohos.file.fs';
import picker from '@ohos.file.picker';

/**
 * zremote/app（鸿蒙车道 C）：支持打开应用系统设置与系统图库选图识别二维码。
 */
const CHANNEL_NAME = 'zremote/app';

export class ZRemoteAppSettingsChannel {
  private channel: MethodChannel | null = null;
  private readonly context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  register(messenger: BinaryMessenger): void {
    this.channel = new MethodChannel(messenger, CHANNEL_NAME);
    this.channel.setMethodCallHandler(new ZRemoteAppSettingsHandler(this));
  }

  openAppSettings(result: MethodResult): void {
    const want: Want = {
      action: 'action.settings.app.info',
      parameters: { 'appId': this.context.abilityInfo.bundleName },
    };
    this.context.startAbility(want)
      .then(() => {
        result.success(null);
      })
      .catch((err: BusinessError) => {
        result.error('open_failed', `${err.code}: ${err.message}`, null);
      });
  }

  pickImage(result: MethodResult): void {
    try {
      const options = new picker.PhotoSelectOptions();
      options.MIMEType = picker.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = 1;
      const photoPicker = new picker.PhotoViewPicker();
      photoPicker.select(options)
        .then((selected: picker.PhotoSelectResult) => {
          const uris = selected.photoUris;
          if (!uris || uris.length === 0 || !uris[0]) {
            result.success(null);
            return;
          }
          let srcFile: fs.File | null = null;
          try {
            srcFile = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
            const destPath = `${this.context.cacheDir}/qr_album_pick.img`;
            fs.copyFileSync(srcFile.fd, destPath);
            result.success(destPath);
          } catch (_copyErr) {
            result.success(null);
          } finally {
            if (srcFile != null) {
              try {
                fs.closeSync(srcFile);
              } catch (_closeErr) {
              }
            }
          }
        })
        .catch((_err: BusinessError) => {
          result.success(null);
        });
    } catch (_err) {
      result.success(null);
    }
  }
}

class ZRemoteAppSettingsHandler implements MethodCallHandler {
  private readonly owner: ZRemoteAppSettingsChannel;

  constructor(owner: ZRemoteAppSettingsChannel) {
    this.owner = owner;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'openAppSettings') {
      this.owner.openAppSettings(result);
    } else if (call.method === 'pickImage') {
      this.owner.pickImage(result);
    } else {
      result.notImplemented();
    }
  }
}
