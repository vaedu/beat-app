/**
 * 意见反馈页（SET-007 + API-FBK-01 / API-FBK-02，EXP-009，独立路由页）：
 * - 选择反馈类型（问题/建议/体验）并填写正文（≤5000 字符）
 * - 可选上传 jpg/jpeg/png 截图（≤2 MB，最多 3 张），选择后立即经 API-FBK-01 上传
 * - 可选留下回复邮箱，仅用于开发者手动联系，不承诺一定回复
 * - 提交 API-FBK-02 由服务端发送邮件；附件链接作为 content 的一部分提交
 * - 网络失败重试沿用同一 feedbackId，成功后才展示成功状态
 */
import { router } from '@kit.ArkUI';
import { fileIo as fs } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { BeatFeedbackApi } from '../api/BeatFeedbackApi';
import { BeatApiError } from '../api/BeatHttp';
import { BeatStore } from '../data/BeatStore';
import { BeatTheme } from '../utils/BeatTheme';

const FEEDBACK_TYPE_NAMES: string[] = ['问题', '建议', '体验'];
const FEEDBACK_TYPE_VALUES: string[] = ['PROBLEM', 'SUGGESTION', 'EXPERIENCE'];
const MAX_IMAGES: number = 3;
const MAX_CONTENT_LENGTH: number = 5000;
const EMAIL_PATTERN: RegExp = new RegExp('^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$');

class BeatFeedbackImage {
  id: string = '';
  uri: string = '';
  name: string = '';
  size: number = 0;
  uploading: boolean = false;
  url: string = '';
  error: string = '';

  constructor(id: string, uri: string, name: string, size: number) {
    this.id = id;
    this.uri = uri;
    this.name = name;
    this.size = size;
  }

  copyWith(uploading: boolean, url: string, error: string): BeatFeedbackImage {
    const next: BeatFeedbackImage = new BeatFeedbackImage(this.id, this.uri, this.name, this.size);
    next.uploading = uploading;
    next.url = url;
    next.error = error;
    return next;
  }
}

@Entry
@Component
struct FeedbackPage {
  @State typeIdx: number = 0;
  @State content: string = '';
  @State images: BeatFeedbackImage[] = [];
  @State replyEnabled: boolean = false;
  @State replyEmail: string = '';
  @State sending: boolean = false;
  @State submitted: boolean = false;
  @State progressText: string = '';
  @StorageLink('beatSafeTop') safeTop: number = 0;
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  private feedbackId: string = '';
  private loggedIn: boolean = false;
  /** 进行中的附件上传任务（key = 图片 id），提交时统一等待 */
  private uploadTasks: Map<string, Promise<void>> = new Map<string, Promise<void>>();

  aboutToAppear(): void {
    this.feedbackId = 'fb_' + Date.now().toString() + Math.floor(Math.random() * 10000).toString();
    this.loggedIn = BeatStore.getInstance().account !== null;
  }

  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2000 });
  }

  private close(): void {
    router.back();
  }

  /** 从相册选择图片，仅接受 jpg/jpeg/png 且单张 ≤ 2 MB */
  private async pickImages(): Promise<void> {
    if (!this.loggedIn) {
      this.toast('提交反馈需先登录华为账号');
      return;
    }
    const remain: number = MAX_IMAGES - this.images.length;
    if (remain <= 0) {
      this.toast('最多上传 ' + MAX_IMAGES + ' 张截图');
      return;
    }
    const picker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
    const opt: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
    opt.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    opt.maxSelectNumber = remain;
    let uris: string[] = [];
    try {
      const result: photoAccessHelper.PhotoSelectResult = await picker.select(opt);
      uris = result.photoUris;
    } catch (e) {
      this.toast('选择图片失败，请重试');
      return;
    }
    if (uris === null || uris === undefined || uris.length === 0) {
      return;
    }
    const added: BeatFeedbackImage[] = [];
    for (let i = 0; i < uris.length && this.images.length + added.length < MAX_IMAGES; i++) {
      const uri: string = uris[i];
      const name: string = FeedbackPage.fileNameOf(uri);
      if (!BeatFeedbackApi.isAllowedName(name)) {
        this.toast('仅支持 jpg、jpeg、png 格式的图片');
        continue;
      }
      let size: number = 0;
      try {
        size = fs.statSync(uri).size;
      } catch (e) {
        this.toast('读取图片失败，请重试');
        continue;
      }
      if (size > BeatFeedbackApi.MAX_FILE_BYTES) {
        this.toast('图片大小不能超过 2 MB');
        continue;
      }
      const id: string = 'img_' + Date.now().toString() + '_' + i.toString() + '_' +
        Math.floor(Math.random() * 10000).toString();
      added.push(new BeatFeedbackImage(id, uri, name, size));
    }
    if (added.length > 0) {
      this.images = this.images.concat(added);
      // 选择完成即开始上传，提交时复用已上传的访问链接
      added.forEach((img: BeatFeedbackImage) => {
        this.startUpload(img);
      });
    }
  }

  /** 启动单张图片上传（不阻塞选择交互），结果回写到列表状态 */
  private startUpload(img: BeatFeedbackImage): void {
    this.updateImage(img.id, true, '', '');
    const task: Promise<void> = this.uploadOne(img);
    this.uploadTasks.set(img.id, task);
    task.then(() => {
      this.uploadTasks.delete(img.id);
    });
  }

  private async uploadOne(img: BeatFeedbackImage): Promise<void> {
    try {
      const data = await BeatFeedbackApi.uploadAttachment(this.feedbackId, img.uri, img.name, img.size);
      this.updateImage(img.id, false, data.url, '');
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      const msg: string = err.code === 70101 ? err.msg :
        (err.msg.length > 0 ? err.msg : '上传失败，请重试');
      this.updateImage(img.id, false, '', msg);
    }
  }

  /** 按 id 回写图片上传状态（替换对象以触发刷新） */
  private updateImage(id: string, uploading: boolean, url: string, error: string): void {
    const next: BeatFeedbackImage[] = [];
    this.images.forEach((img: BeatFeedbackImage) => {
      if (img.id === id) {
        next.push(img.copyWith(uploading, url, error));
      } else {
        next.push(img);
      }
    });
    this.images = next;
  }

  /** 上传失败后点击缩略图重试 */
  private retryUpload(index: number): void {
    if (index < 0 || index >= this.images.length) {
      return;
    }
    const img: BeatFeedbackImage = this.images[index];
    if (img.uploading || img.url.length > 0) {
      return;
    }
    this.startUpload(img);
  }

  private imageStatus(img: BeatFeedbackImage): string {
    if (img.uploading) {
      return '上传中…';
    }
    if (img.url.length > 0) {
      return '已上传';
    }
    return '上传失败·点击重试';
  }

  private imageStatusColor(img: BeatFeedbackImage): string {
    if (img.uploading) {
      return BeatTheme.TEXT2;
    }
    if (img.url.length > 0) {
      return BeatTheme.SUCCESS;
    }
    return BeatTheme.RED;
  }

  /** 校验并提交：等待附件上传完成，再调用 API-FBK-02 */
  private async send(): Promise<void> {
    if (this.sending || this.submitted) {
      return;
    }
    if (!this.loggedIn) {
      this.toast('提交反馈需先登录华为账号');
      return;
    }
    const text: string = this.content.trim();
    if (text.length === 0) {
      this.toast('请填写反馈内容');
      return;
    }
    if (this.replyEnabled) {
      const email: string = this.replyEmail.trim();
      if (email.length === 0) {
        this.toast('请填写有效的回复邮箱');
        return;
      }
      if (!EMAIL_PATTERN.test(email)) {
        this.toast('回复邮箱格式不正确');
        return;
      }
    }
    this.sending = true;
    const urls: string[] = [];
    if (this.images.length > 0) {
      const pending: Promise<void>[] = [];
      this.uploadTasks.forEach((task: Promise<void>) => {
        pending.push(task);
      });
      if (pending.length > 0) {
        this.progressText = '正在等待图片上传…';
        await Promise.all(pending);
      }
      let failed: boolean = false;
      this.images.forEach((img: BeatFeedbackImage) => {
        if (img.url.length > 0) {
          urls.push(img.url);
        } else {
          failed = true;
        }
      });
      if (failed) {
        this.sending = false;
        this.progressText = '';
        this.toast('有图片未上传成功，请点击缩略图重试或移除');
        return;
      }
    }
    const replyEmail: string = this.replyEnabled ? this.replyEmail.trim() : '';
    const mailContent: string = this.buildContent(text, replyEmail, urls);
    if (mailContent.length > MAX_CONTENT_LENGTH) {
      this.sending = false;
      this.progressText = '';
      this.toast('反馈内容过长，请精简后重试');
      return;
    }
    this.progressText = '正在提交反馈…';
    try {
      await BeatFeedbackApi.submit(this.feedbackId, FEEDBACK_TYPE_VALUES[this.typeIdx], mailContent);
      this.submitted = true;
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      let msg: string = err.msg;
      if (err.code === 90002) {
        msg = '反馈邮件服务暂不可用，请稍后重试';
      } else if (err.code === 401 || err.code === 20004) {
        msg = '登录已失效，请重新登录后再试';
      } else if (msg.length === 0) {
        msg = '提交失败，请稍后重试';
      }
      this.toast(msg);
    }
    this.sending = false;
    this.progressText = '';
  }

  /**
   * 按约定顺序组装 content：正文、回复邮箱、附件链接、署名。
   * 不含反馈类型、反馈编号与邮件主题（由服务端生成）。
   */
  private buildContent(text: string, replyEmail: string, urls: string[]): string {
    let out: string = text;
    if (replyEmail.length > 0) {
      out += '\n\n【回复邮箱】' + replyEmail;
    }
    if (urls.length > 0) {
      out += '\n\n【附件链接】';
      urls.forEach((u: string, i: number) => {
        out += '\n' + (i + 1).toString() + '. ' + FeedbackPage.normalizeUrl(u);
      });
    }
    out += '\n\n—— 来自 Beat计薪 App';
    return out;
  }

  /** 附件链接统一带 https 前缀（已带 http/https 则原样使用） */
  private static normalizeUrl(url: string): string {
    const lower: string = url.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return url;
    }
    return 'https://' + url;
  }

  /** 从 picker URI 中提取文件名 */
  private static fileNameOf(uri: string): string {
    const q: number = uri.indexOf('?');
    const path: string = q >= 0 ? uri.substring(0, q) : uri;
    const slash: number = path.lastIndexOf('/');
    let name: string = slash >= 0 ? path.substring(slash + 1) : path;
    try {
      name = decodeURIComponent(name);
    } catch (e) {
      // 保留原文件名
    }
    return name;
  }

  @Builder
  typeChip(name: string, index: number) {
    Text(name)
      .fontSize(13)
      .fontColor(this.typeIdx === index ? '#FFFFFF' : BeatTheme.TEXT)
      .backgroundColor(this.typeIdx === index ? BeatTheme.PRIMARY : BeatTheme.BG)
      .borderRadius(16)
      .height(32)
      .padding({ left: 18, right: 18 })
      .textAlign(TextAlign.Center)
      .onClick(() => {
        this.typeIdx = index;
      })
  }

  @Builder
  titleBar() {
    Row() {
      Text('<')
        .fontSize(22)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.TEXT)
        .width(40)
        .height(40)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.close();
        })
      Text('意见反馈')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.TEXT)
      Blank()
      Row()
        .width(40)
    }
    .width('100%')
    .padding({ left: 8, right: 8, top: this.safeTop + 6 })
  }

  @Builder
  successView() {
    Column({ space: 12 }) {
      Row() {
        Image($r('app.media.ic_emoji_check'))
          .width(40)
          .height(40)
      }
      .width(72)
      .height(72)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(BeatTheme.PRIMARY_SOFT)
      .borderRadius(36)
      Text('反馈已提交')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.TEXT)
      Text('感谢你的反馈，我们会尽快查看处理。')
        .fontSize(13)
        .fontColor(BeatTheme.TEXT2)
        .textAlign(TextAlign.Center)
      Button('返回')
        .fontSize(14)
        .height(42)
        .width(160)
        .fontColor('#FFFFFF')
        .backgroundColor(BeatTheme.PRIMARY)
        .borderRadius(21)
        .margin({ top: 12 })
        .onClick(() => {
          this.close();
        })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .padding({ bottom: this.safeBottom + 24 })
  }

  build() {
    Column() {
      this.titleBar()
      if (this.submitted) {
        this.successView()
      } else {
        Scroll() {
          Column({ space: 14 }) {
            Text(this.loggedIn ?
              '反馈将直接提交给开发者；截图会先上传至服务器并随反馈一并发送。' :
              '提交反馈需先登录华为账号。')
              .fontSize(12)
              .fontColor(this.loggedIn ? BeatTheme.TEXT2 : BeatTheme.RED)
              .width('100%')
              .margin({ top: 4 })

            Column({ space: 8 }) {
              Text('反馈类型')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(BeatTheme.TEXT)
                .width('100%')
              Row({ space: 10 }) {
                this.typeChip(FEEDBACK_TYPE_NAMES[0], 0)
                this.typeChip(FEEDBACK_TYPE_NAMES[1], 1)
                this.typeChip(FEEDBACK_TYPE_NAMES[2], 2)
              }
              .width('100%')
            }
            .width('100%')
            .padding(14)
            .backgroundColor(BeatTheme.CARD)
            .borderRadius(20)
            .alignItems(HorizontalAlign.Start)

            Column({ space: 8 }) {
              Text('反馈内容')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(BeatTheme.TEXT)
                .width('100%')
              TextArea({ text: this.content, placeholder: '请描述遇到的问题或建议，便于我们定位与改进' })
                .height(130)
                .fontSize(13)
                .fontColor(BeatTheme.TEXT)
                .placeholderColor(BeatTheme.TEXT2)
                .caretColor(BeatTheme.PRIMARY)
                .backgroundColor(BeatTheme.BG)
                .borderRadius(12)
                .maxLength(MAX_CONTENT_LENGTH)
                .onChange((v: string) => {
                  this.content = v;
                })
            }
            .width('100%')
            .padding(14)
            .backgroundColor(BeatTheme.CARD)
            .borderRadius(20)
            .alignItems(HorizontalAlign.Start)

            Column({ space: 10 }) {
              Row() {
                Column({ space: 2 }) {
                  Text('留下回复邮箱（选填）')
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(BeatTheme.TEXT)
                  Text('仅用于开发者手动联系，不承诺一定回复')
                    .fontSize(11)
                    .fontColor(BeatTheme.TEXT2)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.replyEnabled })
                  .selectedColor(BeatTheme.PRIMARY)
                  .switchStyle({ unselectedColor: BeatTheme.SWITCH_TRACK_OFF, pointColor: BeatTheme.SWITCH_POINT })
                  .onChange((value: boolean) => {
                    this.replyEnabled = value;
                    if (value) {
                      this.toast('请填写有效的回复邮箱');
                    }
                  })
              }
              .width('100%')
              if (this.replyEnabled) {
                TextInput({ text: this.replyEmail, placeholder: 'user@example.com' })
                  .type(InputType.Email)
                  .height(40)
                  .fontSize(13)
                  .fontColor(BeatTheme.TEXT)
                  .placeholderColor(BeatTheme.TEXT2)
                  .caretColor(BeatTheme.PRIMARY)
                  .backgroundColor(BeatTheme.BG)
                  .borderRadius(10)
                  .onChange((v: string) => {
                    this.replyEmail = v;
                  })
              }
            }
            .width('100%')
            .padding(14)
            .backgroundColor(BeatTheme.CARD)
            .borderRadius(20)
            .alignItems(HorizontalAlign.Start)

            Column({ space: 10 }) {
              Row() {
                Text('截图附件（选填）')
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(BeatTheme.TEXT)
                  .layoutWeight(1)
                Text(this.images.length.toString() + '/' + MAX_IMAGES)
                  .fontSize(12)
                  .fontColor(BeatTheme.TEXT2)
              }
              .width('100%')
              if (this.images.length > 0) {
                Row({ space: 10 }) {
                  ForEach(this.images, (img: BeatFeedbackImage, index: number) => {
                    Column({ space: 3 }) {
                      Stack({ alignContent: Alignment.TopEnd }) {
                        Image(img.uri)
                          .width(72)
                          .height(72)
                          .borderRadius(12)
                          .objectFit(ImageFit.Cover)
                        Text('×')
                          .fontSize(12)
                          .fontColor('#FFFFFF')
                          .width(20)
                          .height(20)
                          .textAlign(TextAlign.Center)
                          .backgroundColor('rgba(0,0,0,0.55)')
                          .borderRadius(10)
                          .margin({ top: 4, right: 4 })
                          .onClick(() => {
                            this.removeImage(index);
                          })
                      }
                      .onClick(() => {
                        this.retryUpload(index);
                      })
                      Text(this.imageStatus(img))
                        .fontSize(9)
                        .fontColor(this.imageStatusColor(img))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .width(72)
                        .textAlign(TextAlign.Center)
                    }
                  }, (img: BeatFeedbackImage, index: number) => img.id + img.uploading.toString() +
                    img.url.length.toString() + img.error)
                }
                .width('100%')
              }
              Row({ space: 8 }) {
                Text('+')
                  .fontSize(20)
                  .fontColor(this.loggedIn ? BeatTheme.PRIMARY : BeatTheme.TEXT2)
                  .width(36)
                  .height(36)
                  .textAlign(TextAlign.Center)
                  .backgroundColor(BeatTheme.BG)
                  .borderRadius(12)
                Column({ space: 2 }) {
                  Text(this.loggedIn ? '添加截图' : '登录后可添加截图')
                    .fontSize(13)
                    .fontColor(this.loggedIn ? BeatTheme.TEXT : BeatTheme.TEXT2)
                  Text('仅支持 jpg、jpeg、png，单张不超过 2 MB')
                    .fontSize(11)
                    .fontColor(BeatTheme.TEXT2)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
              }
              .width('100%')
              .onClick(() => {
                this.pickImages();
              })
            }
            .width('100%')
            .padding(14)
            .backgroundColor(BeatTheme.CARD)
            .borderRadius(20)
            .alignItems(HorizontalAlign.Start)

            Row({ space: 12 }) {
              Button('取消')
                .fontSize(14)
                .height(42)
                .layoutWeight(1)
                .fontColor(BeatTheme.TEXT)
                .backgroundColor(BeatTheme.BG)
                .borderRadius(21)
                .enabled(!this.sending)
                .onClick(() => {
                  this.close();
                })
              Button(this.sending ? this.progressText : '提交反馈')
                .fontSize(14)
                .height(42)
                .layoutWeight(2)
                .fontColor('#FFFFFF')
                .backgroundColor(this.loggedIn ? BeatTheme.PRIMARY : BeatTheme.TEXT2)
                .borderRadius(21)
                .enabled(!this.sending)
                .onClick(() => {
                  this.send();
                })
            }
            .width('100%')
            .margin({ bottom: 12 })
          }
          .width('100%')
          .padding({ left: 16, right: 16, bottom: this.safeBottom + 16 })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(BeatTheme.BG)
  }

  private removeImage(index: number): void {
    const next: BeatFeedbackImage[] = [];
    this.images.forEach((img: BeatFeedbackImage, i: number) => {
      if (i !== index) {
        next.push(img);
      }
    });
    this.images = next;
  }
}
