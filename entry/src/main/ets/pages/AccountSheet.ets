/**
 * 账号页（华为账号标准登录，AUTH-001/009/011/012）：
 * - 登录：拉起华为账号授权（Account Kit 授权码）→ 后端换取 Token（API-AUTH-01）
 * - 登录成功后检测本机游客数据并引导迁移（MIG-001）
 * - 云同步：单独同意弹窗（PRV-004）→ PUT /sync/consent 开启（PRV-009/010），
 *   开启后新建/编辑的工时记录自动进入待同步队列并 Push（API-SYNC-01）
 * - 同步状态/对账（API-SYNC-03）：展示云端各类数据数量、最近上传/下载时间、活动计时会话
 * - 关闭并清除云端数据（API-SYNC-06，PRV-012）：二次确认 → 撤回同意 + 物理删除云端业务数据
 * - 切换账号：重新拉起华为账号授权（复用登录接口），换取新 Token 覆盖本地登录态
 * - 退出登录（API-AUTH-03 本机 Token 吊销）/ 注销账号（API-AUTH-06，二次确认 + 7 天冷静期）
 * - 取消授权/暂不登录保持游客可用（AUTH-012）
 */
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { router } from '@kit.ArkUI';
import { BeatStore } from '../data/BeatStore';
import { BeatFmt } from '../utils/BeatFormat';
import { BeatTheme, PRIVACY_URL } from '../utils/BeatTheme';
import { BeatBreakpoint } from '../utils/BeatBreakpoint';
import { BeatHuaweiAuth } from '../api/BeatHuaweiAuth';
import { BeatAuthApi } from '../api/BeatAuthApi';
import { BeatApiError, BeatApiErrMsg, BeatLocalErr, BeatHttp } from '../api/BeatHttp';
import { BeatApiConfig, BeatEnv } from '../api/BeatApiConfig';
import { BeatSyncApi } from '../api/BeatSyncApi';
import { BeatSync } from '../service/BeatSync';
import { BeatMigration } from '../service/BeatMigration';
import { BeatAccountGuard } from '../service/BeatAccountGuard';
import { BeatMigrationState } from '../model/BeatModels';
import { CloudDataDebugSheet } from './CloudDataDebugSheet';
import {
  BeatSyncConsent, BeatLoginData, BeatSyncStatus,
  BeatSyncClearData, BeatSyncEntityCounts
} from '../api/BeatApiModels';

/** 云端数据查询调试入口总开关：自测完成，置 false 隐藏入口（调试页代码保留备用） */
const SHOW_CLOUD_DEBUG: boolean = false;
const OWN_DOMAIN: number = 0x0001;
const OWN_TAG: string = 'AccountOwnership';

/**
 * 云同步单独同意弹窗（PRV-004，区别于登录同意）：
 * AlertDialog 的 message 为纯文本，无法内嵌可点击链接，
 * 故用 @CustomDialog + MutableStyledString（GestureStyle 富文本）实现，
 * 正文中《隐私政策》可点击跳转应用隐私政策（1.2 条款）。
 */
@CustomDialog
struct ConsentPolicyDialog {
  controller?: CustomDialogController;
  openPrivacy: () => void = () => {};
  onAgree: () => void = () => {};

  private static readonly MSG: string = '开启后，您的工时记录、计薪设置、薪资台账等数据将上传至服务器，' +
    '用于备份和多设备同步。其中工资、收入属于个人敏感信息，' +
    '具体收集范围及处理方式详见《隐私政策》1.2 条款。';
  private static readonly LINK_TEXT: string = '《隐私政策》';

  private linkStart: number = ConsentPolicyDialog.MSG.indexOf(ConsentPolicyDialog.LINK_TEXT);
  private linkLen: number = ConsentPolicyDialog.LINK_TEXT.length;
  private textController: TextController = new TextController();
  private styledMsg: MutableStyledString = new MutableStyledString(ConsentPolicyDialog.MSG, [
    {
      start: this.linkStart,
      length: this.linkLen,
      styledKey: StyledStringKey.FONT,
      styledValue: new TextStyle({ fontColor: BeatTheme.PRIMARY })
    },
    {
      start: this.linkStart,
      length: this.linkLen,
      styledKey: StyledStringKey.DECORATION,
      styledValue: new DecorationStyle({
        type: TextDecorationType.Underline,
        color: BeatTheme.PRIMARY
      })
    },
    {
      start: this.linkStart,
      length: this.linkLen,
      styledKey: StyledStringKey.GESTURE,
      styledValue: new GestureStyle({
        onClick: (): void => {
          this.openPrivacy();
        }
      })
    }
  ]);

  build() {
    Column({ space: 16 }) {
      Text('开启云同步')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.TEXT)
        .alignSelf(ItemAlign.Start)
      Text(undefined, { controller: this.textController })
        .fontSize(14)
        .fontColor(BeatTheme.TEXT2)
        .lineHeight(22)
        .onAppear(() => {
          this.textController.setStyledString(this.styledMsg);
        })
      Row({ space: 12 }) {
        Button('暂不开启')
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontColor(BeatTheme.TEXT)
          .backgroundColor(BeatTheme.BG)
          .borderRadius(20)
          .onClick(() => {
            this.controller?.close();
          })
        Button('同意并开启')
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontColor('#FFFFFF')
          .backgroundColor(BeatTheme.PRIMARY)
          .borderRadius(20)
          .onClick(() => {
            this.controller?.close();
            this.onAgree();
          })
      }
      .width('100%')
      .margin({ top: 4 })
    }
    .width('100%')
    .padding(24)
    .backgroundColor(BeatTheme.CARD)
    .borderRadius(20)
  }
}

@Component
export struct AccountSheet {
  onToast: (msg: string) => void = (msg: string) => {};
  onStateChanged: () => void = () => {};
  onClose: () => void = () => {};

  /** 底部导航条安全区高度（vp）：半模态内容底部避让，避免误触导航条 */
  @StorageLink('beatSafeBottom') safeBottom: number = 0;

  @State logged: boolean = false;
  @State busy: boolean = false;
  @State accNickname: string = '';
  @State accAvatar: string = 'smile';
  @State accAvatarUrl: string = '';
  @State accCreated: string = '';
  @State syncOn: boolean = false;
  @State syncPending: number = 0;
  @State syncFailed: number = 0;
  /** 数据迁移行状态文案（打开/迁移后刷新） */
  @State migLabel: string = '本地数据可迁移';
  /** 调试签名包（appProvisionType=debug）才显示调试入口（云端查询 / 后端环境切换） */
  @State debugMode: boolean = false;
  @State cloudDbgShow: boolean = false;
  /** 调试后端环境选项：0=ngrok（REMOTE）、1=正式服（PROD），仅调试包可见 */
  @State dbgEnvIdx: number = 0;
  /** 本地数据归属账号与当前目标账号不一致：暂停同步并等待用户选择 */
  @State ownerMismatchShow: boolean = false;
  @State mismatchOwnerId: string = '';
  @State mismatchOwnerName: string = '';
  @State mismatchTargetId: string = '';
  @State mismatchTargetNick: string = '';

  /** 待确认的新账号登录结果（归属冲突未处理前不覆盖本地 Token/账号） */
  private pendingLoginData: BeatLoginData | null = null;

  private static readonly DBG_ENV_NAMES: string[] = ['ngrok（REMOTE）', '正式服（PROD）'];

  private store: BeatStore = BeatStore.getInstance();

  /** 云同步同意弹窗依赖的当前政策版本（弹窗确认时使用，TMR 期间由 showConsentDialog 更新） */
  private consentPolicyVersion: string = '';
  private consentDlg: CustomDialogController = new CustomDialogController({
    builder: ConsentPolicyDialog({
      openPrivacy: (): void => {
        const ctx = getContext(this) as common.UIAbilityContext;
        ctx.openLink(PRIVACY_URL, { appLinkingOnly: false }).catch(() => {
          this.onToast('打开链接失败');
        });
      },
      onAgree: (): void => {
        this.doConsent(this.consentPolicyVersion);
      }
    }),
    autoCancel: true,
    customStyle: true
  });

  aboutToAppear(): void {
    this.sync();
    if (this.store.hasOwnerMismatch()) {
      hilog.info(OWN_DOMAIN, OWN_TAG,
        '检测到启动归属冲突：accountId=%{public}s dataOwnerId=%{public}s reason=ACCOUNT_OWNER_MISMATCH',
        this.store.getCurrentAccountId(), this.store.getLocalDataOwnerId());
    } else {
      this.refreshConsent();
    }
    this.refreshMigLabel();
    this.checkDebugMode();
    this.dbgEnvIdx = BeatApiConfig.currentEnv() === BeatEnv.PROD ? 1 : 0;
  }

  aboutToDisappear(): void {
    BeatAccountGuard.resume();
  }

  /** 调试包判定（编译模式 + 调试证书 + 运行态联合校验）：发布包不显示调试入口 */
  private async checkDebugMode(): Promise<void> {
    await BeatApiConfig.init(getContext(this));
    this.debugMode = BeatApiConfig.isDebugBuild();
  }

  /** 调试后端环境 Select 选项 */
  private dbgEnvOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    AccountSheet.DBG_ENV_NAMES.forEach((n: string) => {
      out.push({ value: n });
    });
    return out;
  }

  /** 调试切换后端环境（REMOTE=ngrok 转发 / PROD=正式服），仅调试包生效，清内存 Token 避免跨环境串用 */
  private pickDebugEnv(idx: number): void {
    if (!BeatApiConfig.isDebugBuild()) {
      this.onToast('发布版本已固定使用正式服务，不支持切换后端环境');
      this.dbgEnvIdx = BeatApiConfig.currentEnv() === BeatEnv.PROD ? 1 : 0;
      return;
    }
    if (idx === this.dbgEnvIdx) {
      return;
    }
    this.dbgEnvIdx = idx;
    BeatApiConfig.setEnvOverride(idx === 1 ? BeatEnv.PROD : BeatEnv.REMOTE);
    BeatHttp.clearAccessToken();
    this.onToast('已切换后端：' + AccountSheet.DBG_ENV_NAMES[idx] +
      '（本次运行有效，登录态异常请重新登录）');
  }

  private sync(): void {
    const acc = this.store.account;
    this.logged = acc !== null;
    if (acc !== null) {
      this.accNickname = acc.nickname;
      this.accAvatar = acc.avatar;
      this.accAvatarUrl = acc.avatarUrl;
      this.accCreated = BeatFmt.fmtYmd(new Date(acc.createdAt));
    }
    if (this.store.hasOwnerMismatch()) {
      this.ownerMismatchShow = true;
      this.mismatchOwnerId = this.store.getLocalDataOwnerId();
      if (this.mismatchOwnerName.length === 0) {
        this.mismatchOwnerName = this.maskAccountId(this.mismatchOwnerId);
      }
      this.mismatchTargetId = this.store.getCurrentAccountId();
      if (acc !== null) {
        this.mismatchTargetNick = acc.nickname;
      }
    }
    this.syncOn = this.store.canSyncNow();
    this.refreshSyncStats();
  }

  private maskAccountId(id: string): string {
    if (id.length === 0) {
      return '游客';
    }
    return id.length > 8 ? id.substring(0, 8) + '…' : id;
  }

  private async refreshSyncStats(): Promise<void> {
    const stats = await this.store.syncQueueCounts();
    this.syncPending = stats.pending;
    this.syncFailed = stats.rejected + stats.failed + stats.conflict;
  }

  /** 打开时刷新云同步同意状态（API-SYNC-04，他端撤回/政策升级时同步本地标志） */
  private async refreshConsent(): Promise<void> {
    if (!this.store.isLogged() || this.store.hasOwnerMismatch() || this.ownerMismatchShow) {
      return;
    }
    try {
      const c: BeatSyncConsent = await BeatSyncApi.getConsent();
      await this.store.setSyncConsented(c.consented, c.consented ? c.currentPolicyVersion : '');
      this.syncOn = this.store.syncConsented;
      this.refreshSyncStats();
    } catch (e) {
      // 网络失败保持本地缓存状态
    }
  }

  /** 开启云同步入口：先向服务端确认同意状态；未同意展示单独同意弹窗，已同意直接同步 */
  private openConsent(): void {
    if (this.busy) {
      return;
    }
    this.busy = true;
    BeatSyncApi.getConsent().then((c: BeatSyncConsent) => {
      this.store.setSyncConsented(c.consented, c.consented ? c.currentPolicyVersion : '').then((): void => {
        this.busy = false;
        this.sync();
        if (c.consented) {
          this.doSyncNow();
        } else {
          this.showConsentDialog(c.currentPolicyVersion);
        }
      }).catch((e: object): void => {
        this.busy = false;
        this.fail(e);
      });
    }).catch((e: object) => {
      this.busy = false;
      const err: BeatApiError = e as BeatApiError;
      if (err.code === 20009 || err.httpStatus === 403) {
        this.showConsentDialog(this.store.syncPolicyVersion);
      } else {
        this.fail(e);
      }
    });
  }

  /** 云同步单独同意弹窗（区别于登录同意，PRV-004）：《隐私政策》1.2 条款可点击跳转 */
  private showConsentDialog(policyVersion: string): void {
    this.consentPolicyVersion = policyVersion;
    this.consentDlg.open();
  }

  /** 同意云同步：PUT /sync/consent（API-SYNC-03，PRV-010），成功后先初次上传（补录）历史数据再推送 */
  private async doConsent(policyVersion: string): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      await BeatSyncApi.putConsent(true, policyVersion);
      await this.store.setSyncConsented(true, policyVersion);
      this.syncOn = true;
      this.store.pushNotification('云同步已开启',
        '新建的工时记录将自动同步到云端（政策版本 ' + policyVersion + '）。');
      // 初次上传（补录）：本地历史工时记录与设置生成变更入队（每个开启周期仅一次）
      await BeatSync.backfillOnce();
      this.refreshSyncStats();
      BeatSync.scheduleNow();
      this.onToast('云同步已开启');
    } catch (e) {
      this.fail(e);
    } finally {
      this.busy = false;
    }
  }

  /** 手动触发一轮同步并提示结果（API-SYNC-01） */
  private async doSyncNow(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const msg: string = await BeatSync.syncNow();
      this.onToast(msg);
      this.refreshSyncStats();
    } finally {
      this.busy = false;
    }
  }

  /** 手动"重试失败项"：被拒/网络失败/冲突条目按本地最新内容重新生成并重推 */
  private async doRetryFailed(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const msg: string = await BeatSync.retryFailedManual();
      this.onToast(msg);
      this.refreshSyncStats();
    } finally {
      this.busy = false;
    }
  }

  /** 同步状态时间展示（null / 0 显示"暂无"） */
  private fmtSyncTime(ts: number | null): string {
    if (ts === null || ts <= 0) {
      return '暂无';
    }
    return BeatFmt.fmtYmd(new Date(ts)) + ' ' + BeatFmt.fmtClock(ts);
  }

  /** 同步状态详情页（SYNC-014，API-SYNC-03）：云端数据量 + 本地队列 + 冲突副本处理 */
  private async doSyncStatus(): Promise<void> {
    this.onClose();
    router.pushUrl({ url: 'pages/SyncStatus' }).catch(() => {
      this.onToast('打开同步状态失败');
    });
  }

  /** 关闭并清除云端数据二次确认（PRV-012：说明不可恢复、不影响本机数据） */
  private confirmClearCloud(): void {
    AlertDialog.show({
      title: '关闭并清除云端数据',
      message: '将关闭云同步并删除云端全部业务数据（工时记录、设置、计时会话等），删除后不可恢复，本机数据不受影响。确定清除吗？',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '确认清除',
        fontColor: BeatTheme.RED,
        action: () => {
          this.doClearCloud();
        }
      }
    });
  }

  /** 清除云端数据（API-SYNC-06：撤回同意 + 物理删除；其他设备下次收到 20009 转本地模式） */
  private async doClearCloud(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const r: BeatSyncClearData = await BeatSyncApi.clearData();
      await this.store.setSyncConsented(false, '');
      // 云端已清空：重置本地同步状态（队列/实体版本/游标），
      // 重新开启云同步后初次上传（补录）会把本地数据重新入队全量上传
      await this.store.syncResetLocalState();
      this.syncOn = false;
      this.refreshSyncStats();
      let detail: string = '云端业务数据已全部删除';
      const d: BeatSyncEntityCounts | null = r.deleted;
      if (d !== null && d.workRecords > 0) {
        detail = '已删除云端工时记录 ' + d.workRecords + ' 条、设置 ' + d.settings + ' 项等';
      }
      this.store.pushNotification('云端数据已清除', detail + '，云同步已关闭，本机数据不受影响。');
      this.onToast('云端数据已清除');
    } catch (e) {
      this.fail(e);
    } finally {
      this.busy = false;
    }
  }

  private fail(e: object): void {
    const err: BeatApiError = e as BeatApiError;
    this.onToast(BeatApiErrMsg.of(err));
  }

  /** 新登录结果的账号 ID / 昵称提取 */
  private loginUserId(data: BeatLoginData): string {
    return data.user !== null && data.user.userId !== undefined ? data.user.userId : '';
  }

  private loginUserNickname(data: BeatLoginData): string {
    return data.user !== null && data.user.nickname !== null && data.user.nickname !== undefined &&
      data.user.nickname.length > 0 ? data.user.nickname : '华为用户';
  }

  /** 判断目标登录账号与本地数据归属是否冲突（含旧版本未归属同步数据） */
  private async isOwnerConflict(data: BeatLoginData): Promise<boolean> {
    const targetId: string = this.loginUserId(data);
    if (targetId.length === 0) {
      return false;
    }
    const ownerId: string = this.store.getLocalDataOwnerId();
    if (ownerId.length > 0) {
      return targetId !== ownerId;
    }
    if (this.store.hasLocalData() && await this.store.hasUnownedLegacySyncData()) {
      return true;
    }
    return false;
  }

  /** 暂存归属冲突并展示三选项，不覆盖旧账号 Token/本地数据/队列 */
  private enterOwnerMismatch(data: BeatLoginData, scene: string): void {
    const targetId: string = this.loginUserId(data);
    const ownerId: string = this.store.getLocalDataOwnerId();
    const prevAcc = this.store.account;
    this.pendingLoginData = data;
    this.ownerMismatchShow = true;
    this.mismatchOwnerId = ownerId;
    if (ownerId.length === 0) {
      this.mismatchOwnerName = '原账号（未归属）';
    } else {
      this.mismatchOwnerName = prevAcc !== null && prevAcc.userId === ownerId &&
        prevAcc.nickname.length > 0 ? prevAcc.nickname : this.maskAccountId(ownerId);
    }
    this.mismatchTargetId = targetId;
    this.mismatchTargetNick = this.loginUserNickname(data);
    hilog.info(OWN_DOMAIN, OWN_TAG,
      '归属冲突暂停同步：scene=%{public}s accountId=%{public}s dataOwnerId=%{public}s reason=ACCOUNT_OWNER_MISMATCH',
      scene, targetId, ownerId);
  }

  /** 正式落地登录态（仅在归属校验通过、或用户已明确选择处理方式后调用） */
  private async commitLogin(data: BeatLoginData, isSwitch: boolean, changed: boolean): Promise<void> {
    await BeatAuthApi.applyLogin(data);
    const nickname: string = this.store.account !== null
      ? this.store.account.nickname : '华为用户';
    let consented: boolean = this.store.syncConsented;
    try {
      const c: BeatSyncConsent = await BeatSyncApi.getConsent();
      consented = c.consented;
      await this.store.setSyncConsented(c.consented, c.consented ? c.currentPolicyVersion : '');
    } catch (e) {
      // 网络失败保持登录响应携带的同意状态
    }
    if (isSwitch) {
      if (changed) {
        await this.store.pushNotification('已切换账号', '当前登录账号：' + nickname +
          (consented ? '，云同步已开启。' : '，可在账号管理中开启云同步。'));
        this.onToast('已切换账号：' + nickname);
      } else {
        this.onToast('当前已是该账号');
      }
    } else {
      if (!consented) {
        await this.store.pushNotification('登录成功', '欢迎，' + nickname +
          '！可在下方开启云同步，同步新建的工时记录。');
      } else {
        await this.store.pushNotification('登录成功', '欢迎，' + nickname +
          '！云同步已开启，工时记录将自动同步到云端。');
      }
      this.onToast('登录成功');
      if (consented && this.store.hasLocalData() && this.store.getLocalDataOwnerId().length === 0) {
        this.showMigrate();
      }
    }
    this.sync();
    this.onStateChanged();
    this.refreshMigLabel();
    if (this.store.canSyncNow()) {
      BeatSync.scheduleNow();
    }
  }

  /** 华为账号登录：授权码 → 后端换 Token → 本地落地（AUTH-001） */
  private async doLogin(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const code: string = await BeatHuaweiAuth.fetchAuthorizationCode(ctx, true);
      const data: BeatLoginData = await BeatAuthApi.login('INTERACTIVE', code);
      await BeatAuthApi.resolveLoginIdentity(data);
      if (await this.isOwnerConflict(data)) {
        this.enterOwnerMismatch(data, 'login');
        return;
      }
      await this.commitLogin(data, false, false);
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      hilog.info(OWN_DOMAIN, OWN_TAG,
        '登录失败未改动本地数据：accountId=%{public}s dataOwnerId=%{public}s reason=%{public}d',
        this.store.getCurrentAccountId(), this.store.getLocalDataOwnerId(), err.code);
      if (err.code !== BeatLocalErr.USER_CANCEL) {
        this.fail(e);
      }
    } finally {
      this.busy = false;
    }
  }

  /** 迁移游客数据二次确认（MIG-002：说明内容与去向） */
  private showMigrate(): void {
    AlertDialog.show({
      title: '迁移游客数据',
      message: '检测到本机有' + this.store.localDataSummary() +
        '。将创建迁移任务把游客数据上传到当前账号云端，原数据在本机保留。是否开始迁移？',
      primaryButton: {
        value: '暂不迁移',
        action: () => {
        }
      },
      secondaryButton: {
        value: '开始迁移',
        fontColor: BeatTheme.PRIMARY,
        action: () => {
          this.doMigrate();
        }
      }
    });
  }

  /** 发起/继续游客数据迁移（API-MIG-01/03，创建或恢复迁移任务） */
  private async doMigrate(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const msg: string = await BeatMigration.startMigration();
      this.onToast(msg);
    } finally {
      this.refreshMigLabel();
      this.busy = false;
    }
  }

  /** 数据迁移行状态文案（本机无数据 / 待创建 / 迁移中 / 已完成 / 失败） */
  private async refreshMigLabel(): Promise<void> {
    if (!this.store.isLogged()) {
      this.migLabel = '本地数据可迁移';
      return;
    }
    if (!this.store.hasLocalData()) {
      this.migLabel = '本机无游客数据';
      return;
    }
    try {
      const st: BeatMigrationState | null = await this.store.loadMigrationState();
      if (st === null) {
        this.migLabel = '待创建迁移任务';
      } else if (st.status === 'COMPLETED') {
        this.migLabel = '迁移已完成';
      } else if (st.status === 'UPLOADING') {
        this.migLabel = '迁移进行中';
      } else if (st.status === 'FAILED') {
        this.migLabel = '迁移失败，点击重试';
      } else if (st.status === 'CREATED') {
        this.migLabel = '等待上传数据';
      } else {
        this.migLabel = '迁移未完成，点击继续';
      }
    } catch (e) {
      this.migLabel = '本地数据可迁移';
    }
  }

  /** 切换账号：重新拉起华为账号授权（复用现有登录接口），归属一致才落地，否则暂停同步等待用户选择 */
  private async doSwitchAccount(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    const prevUserId: string = this.store.getCurrentAccountId();
    try {
      await BeatAccountGuard.beginAccountSwitch();
      hilog.info(OWN_DOMAIN, OWN_TAG,
        '开始切换账号：accountId=%{public}s dataOwnerId=%{public}s reason=ACCOUNT_SWITCHING',
        prevUserId, this.store.getLocalDataOwnerId());
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      await BeatHuaweiAuth.cancelAuthorization(ctx);
      const code: string = await BeatHuaweiAuth.fetchAuthorizationCode(ctx, true);
      const data: BeatLoginData = await BeatAuthApi.login('INTERACTIVE', code);
      await BeatAuthApi.resolveLoginIdentity(data);
      const newUserId: string = this.loginUserId(data);
      const ownerId: string = this.store.getLocalDataOwnerId();
      hilog.info(OWN_DOMAIN, OWN_TAG,
        '切换账号授权与登录返回：accountId=%{public}s dataOwnerId=%{public}s targetAccountId=%{public}s',
        prevUserId, ownerId, newUserId);
      if (await this.isOwnerConflict(data)) {
        this.enterOwnerMismatch(data, 'switch');
        BeatAccountGuard.endAccountSwitch();
        return;
      }
      const accountChanged: boolean = prevUserId.length > 0 && newUserId.length > 0 &&
        prevUserId !== newUserId;
      await this.commitLogin(data, true, accountChanged);
      BeatAccountGuard.endAccountSwitch();
    } catch (e) {
      const err: BeatApiError = e as BeatApiError;
      hilog.info(OWN_DOMAIN, OWN_TAG,
        '切换账号失败/取消，本地数据保持不变：accountId=%{public}s dataOwnerId=%{public}s reason=%{public}d',
        prevUserId, this.store.getLocalDataOwnerId(), err.code);
      BeatAccountGuard.endAccountSwitch();
      if (err.code !== BeatLocalErr.USER_CANCEL) {
        this.fail(e);
      }
    } finally {
      this.busy = false;
    }
  }

  /** 选择一：保留本机原账号数据并继续使用原账号（丢弃本次新账号登录结果或退出新账号本地登录） */
  private doKeepOwnerA(): void {
    if (this.busy) {
      return;
    }
    const fromOwner: string = this.store.getLocalDataOwnerId();
    const persistedMismatch: boolean = this.store.hasOwnerMismatch();
    hilog.info(OWN_DOMAIN, OWN_TAG,
      '用户选择：choice=KEEP_OWNER_A accountId=%{public}s dataOwnerId=%{public}s result=pending_resume_owner',
      this.store.getCurrentAccountId(), fromOwner);
    this.pendingLoginData = null;
    this.ownerMismatchShow = false;
    if (persistedMismatch) {
      this.busy = true;
      BeatAuthApi.logout().then((): void => {
        this.busy = false;
        this.sync();
        this.onStateChanged();
        this.onToast('已保留本机原账号数据，请重新登录原账号以恢复同步');
      }).catch((e: object): void => {
        this.busy = false;
        this.sync();
        this.onStateChanged();
        this.onToast('已保留本机原账号数据');
      });
    } else {
      this.sync();
      this.onStateChanged();
      this.onToast('已保留本机原账号数据，未切换账号');
    }
  }

  /** 选择二：清除本机原账号数据后使用新账号（二次确认，确认前不清任何数据） */
  private confirmClearOwnerDataUseB(): void {
    if (this.busy) {
      return;
    }
    AlertDialog.show({
      title: '清除本机原账号数据',
      message: '将清除本机归属于原账号的工时记录、目标、台账、排班、通知与待同步队列，且无法恢复；随后使用当前新账号。确定继续吗？',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '确认清除并使用新账号',
        fontColor: BeatTheme.RED,
        action: () => {
          this.executeClearOwnerDataUseB();
        }
      }
    });
  }

  private async executeClearOwnerDataUseB(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    const data: BeatLoginData | null = this.pendingLoginData;
    const fromOwner: string = this.mismatchOwnerId.length > 0
      ? this.mismatchOwnerId : this.store.getLocalDataOwnerId();
    try {
      if (data !== null) {
        await BeatAuthApi.applyLogin(data);
      }
      await this.store.clearLocalAccountDataForOwner(fromOwner);
      const toAccountId: string = this.store.getCurrentAccountId();
      await this.store.bindLocalDataOwner(toAccountId);
      // 目标账号从游标 0 全量拉取云端数据，避免旧游标/版本表导致云端有数据但拉不下来
      await this.store.resetSyncStateForOwnerFreshPull(toAccountId);
      let consented: boolean = this.store.syncConsented;
      try {
        const c: BeatSyncConsent = await BeatSyncApi.getConsent();
        consented = c.consented;
        await this.store.setSyncConsented(c.consented, c.consented ? c.currentPolicyVersion : '');
      } catch (e) {
        // 网络失败保持登录响应同意状态
      }
      this.pendingLoginData = null;
      this.ownerMismatchShow = false;
      hilog.info(OWN_DOMAIN, OWN_TAG,
        '用户选择：choice=CLEAR_OWNER_DATA_USE_B fromOwnerId=%{public}s accountId=%{public}s dataOwnerId=%{public}s result=success',
        fromOwner, toAccountId, this.store.getLocalDataOwnerId());
      this.sync();
      this.onStateChanged();
      this.refreshMigLabel();
      this.onToast('已清除原账号本机数据，当前使用新账号');
    } catch (e) {
      hilog.warn(OWN_DOMAIN, OWN_TAG,
        '用户选择：choice=CLEAR_OWNER_DATA_USE_B fromOwnerId=%{public}s accountId=%{public}s result=failed',
        fromOwner, this.store.getCurrentAccountId());
      this.fail(e);
      this.sync();
    } finally {
      this.busy = false;
    }
  }

  /** 选择三：进入已有数据迁移流程，把本机原账号数据显式迁移到新账号（需新账号已开启云同步） */
  private async executeMigrateOwnerDataToB(): Promise<void> {
    if (this.busy) {
      return;
    }
    const data: BeatLoginData | null = this.pendingLoginData;
    const fromOwner: string = this.mismatchOwnerId.length > 0
      ? this.mismatchOwnerId : this.store.getLocalDataOwnerId();
    if (data !== null && data.syncConsented !== true) {
      hilog.info(OWN_DOMAIN, OWN_TAG,
        '用户选择：choice=MIGRATE_OWNER_DATA_TO_B accountId=%{public}s dataOwnerId=%{public}s result=blocked_no_consent',
        this.loginUserId(data), fromOwner);
      this.onToast('新账号尚未开启云同步，请先开启云同步后再迁移，或选择其他方式');
      return;
    }
    this.busy = true;
    hilog.info(OWN_DOMAIN, OWN_TAG,
      '用户选择：choice=MIGRATE_OWNER_DATA_TO_B fromOwnerId=%{public}s activeAccountId=%{public}s',
      fromOwner, data !== null ? this.loginUserId(data) : this.store.getCurrentAccountId());
    try {
      if (data !== null) {
        await BeatAuthApi.applyLogin(data);
      }
      let consented: boolean = this.store.syncConsented;
      try {
        const c: BeatSyncConsent = await BeatSyncApi.getConsent();
        consented = c.consented;
        await this.store.setSyncConsented(c.consented, c.consented ? c.currentPolicyVersion : '');
      } catch (e) {
        // 网络失败保持登录响应同意状态
      }
      if (!consented) {
        this.pendingLoginData = null;
        this.ownerMismatchShow = this.store.hasOwnerMismatch();
        this.sync();
        hilog.info(OWN_DOMAIN, OWN_TAG,
          '用户选择：choice=MIGRATE_OWNER_DATA_TO_B result=blocked_no_consent accountId=%{public}s dataOwnerId=%{public}s',
          this.store.getCurrentAccountId(), this.store.getLocalDataOwnerId());
        this.onToast('新账号尚未开启云同步，无法迁移；本机数据已保留');
        return;
      }
      const msg: string = await BeatMigration.startMigration();
      const migrated: boolean = msg.startsWith('迁移已完成') || msg.startsWith('迁移完成');
      if (migrated) {
        const toAccountId: string = this.store.getCurrentAccountId();
        await this.store.finishMigrationOwnershipTransfer(fromOwner, toAccountId);
        this.pendingLoginData = null;
        this.ownerMismatchShow = false;
        this.sync();
        this.onStateChanged();
        this.refreshMigLabel();
        hilog.info(OWN_DOMAIN, OWN_TAG,
          '用户选择：choice=MIGRATE_OWNER_DATA_TO_B fromOwnerId=%{public}s accountId=%{public}s result=success',
          fromOwner, toAccountId);
        this.onToast('本机数据已迁移到新账号');
      } else {
        this.pendingLoginData = null;
        this.ownerMismatchShow = this.store.hasOwnerMismatch();
        this.sync();
        this.refreshMigLabel();
        hilog.info(OWN_DOMAIN, OWN_TAG,
          '用户选择：choice=MIGRATE_OWNER_DATA_TO_B result=not_completed accountId=%{public}s dataOwnerId=%{public}s',
          this.store.getCurrentAccountId(), this.store.getLocalDataOwnerId());
        this.onToast(msg);
      }
    } catch (e) {
      this.pendingLoginData = null;
      this.ownerMismatchShow = this.store.hasOwnerMismatch();
      this.sync();
      hilog.warn(OWN_DOMAIN, OWN_TAG,
        '用户选择：choice=MIGRATE_OWNER_DATA_TO_B result=failed accountId=%{public}s dataOwnerId=%{public}s',
        this.store.getCurrentAccountId(), this.store.getLocalDataOwnerId());
      this.onToast('迁移失败，本机数据已保留');
    } finally {
      this.busy = false;
    }
  }

  private confirmLogout(): void {
    AlertDialog.show({
      title: '退出登录',
      message: '退出后将回到游客模式，本机数据保留。',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '退出',
        fontColor: BeatTheme.RED,
        action: () => {
          this.doLogout();
        }
      }
    });
  }

  private async doLogout(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      await BeatAuthApi.logout();
      this.sync();
      this.onStateChanged();
      this.onToast('已退出登录');
    } catch (e) {
      this.fail(e);
    } finally {
      this.busy = false;
    }
  }

  private confirmDelete(): void {
    AlertDialog.show({
      title: '注销账号',
      message: '注销后账号进入 7 个自然日冷静期，期内登录可撤销注销；不晚于 15 个工作日完成数据删除。确定注销吗？',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '确认注销',
        fontColor: BeatTheme.RED,
        action: () => {
          this.doDelete();
        }
      }
    });
  }

  private async doDelete(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      await BeatAuthApi.deleteAccount();
      this.sync();
      this.onStateChanged();
      this.onToast('注销申请已提交');
    } catch (e) {
      this.fail(e);
    } finally {
      this.busy = false;
    }
  }

  @Builder
  accAvatarView() {    if (this.accAvatarUrl.length > 0) {
      Image(this.accAvatarUrl)
        .width(56)
        .height(56)
        .borderRadius(28)
        .autoResize(true)
        .alt($r('app.media.startIcon'))
        .margin({ top: 8 })
    } else {
      Image(this.accAvatar === 'user'
        ? $r('app.media.ic_emoji_avatar_user')
        : $r('app.media.ic_emoji_avatar_smile'))
        .width(56)
        .height(56)
        .margin({ top: 8 })
    }
  }

  /** 云端数据查询调试页（仅调试签名包可见） */
  @Builder
  cloudDbgBuilder() {
    CloudDataDebugSheet({
      onToast: (msg: string) => {
        this.onToast(msg);
      }
    })
  }

  @Builder
  ownerMismatchPanel() {
    Column({ space: 14 }) {
      Image($r('app.media.ic_emoji_warn'))
        .width(44)
        .height(44)
        .margin({ top: 8 })
      Text('本机数据归属不一致')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(BeatTheme.TEXT)
      Text('当前登录账号：' + this.mismatchTargetNick + '\n本机数据归属：' +
        (this.mismatchOwnerName.length > 0 ? this.mismatchOwnerName : this.maskAccountId(this.mismatchOwnerId)))
        .fontSize(14)
        .fontColor(BeatTheme.TEXT)
        .textAlign(TextAlign.Center)
        .lineHeight(22)
      Text('为避免把原账号的本地数据与待同步队列发送到新账号，云同步已暂停。请选择处理方式：')
        .fontSize(13)
        .fontColor(BeatTheme.TEXT2)
        .textAlign(TextAlign.Center)
        .lineHeight(20)
      Button(this.busy ? '处理中…' : '保留本机数据，继续使用原账号')
        .width('100%')
        .height(44)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
        .backgroundColor(BeatTheme.PRIMARY)
        .borderRadius(22)
        .enabled(!this.busy)
        .onClick(() => {
          this.doKeepOwnerA();
        })
      Button(this.busy ? '处理中…' : '清除本机原账号数据后使用新账号')
        .width('100%')
        .height(44)
        .fontSize(14)
        .fontColor(BeatTheme.RED)
        .backgroundColor(BeatTheme.BG)
        .borderRadius(22)
        .enabled(!this.busy)
        .onClick(() => {
          this.confirmClearOwnerDataUseB();
        })
      Button(this.busy ? '处理中…' : '将本机数据迁移到新账号')
        .width('100%')
        .height(44)
        .fontSize(14)
        .fontColor(BeatTheme.PRIMARY)
        .backgroundColor(BeatTheme.BG)
        .borderRadius(22)
        .enabled(!this.busy)
        .onClick(() => {
          this.executeMigrateOwnerDataToB();
        })
      Text('未作出选择前，本机记录与待同步队列不会被清理，也不会发送同步请求。')
        .fontSize(11)
        .fontColor(BeatTheme.TEXT2)
        .textAlign(TextAlign.Center)
        .padding({ top: 2, bottom: 6 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Scroll() {
      Row() {
        Column({ space: 14 }) {
        if (this.ownerMismatchShow) {
          this.ownerMismatchPanel()
        } else if (!this.logged) {
          // ===== 未登录 =====
          Image($r('app.media.ic_emoji_money'))
            .width(44)
            .height(44)
            .margin({ top: 8 })
          Text('登录 Beat计薪')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(BeatTheme.TEXT)
          Text('使用华为账号一键登录，安全快捷。\n登录后可获得云备份与多设备同步。')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
            .textAlign(TextAlign.Center)

          Button(this.busy ? '正在登录…' : '华为账号登录')
            .width('100%')
            .height(46)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .backgroundColor(BeatTheme.PRIMARY)
            .borderRadius(23)
            .enabled(!this.busy)
            .onClick(() => {
              this.doLogin();
            })

          Text('暂不登录，继续使用游客模式')
            .fontSize(13)
            .fontColor(BeatTheme.TEXT2)
            .padding({ top: 6, bottom: 10 })
            .onClick(() => {
              this.onClose();
            })
        } else {
          // ===== 已登录 =====
          this.accAvatarView()
          Text(this.accNickname)
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(BeatTheme.TEXT)
          Text('注册于 ' + this.accCreated)
            .fontSize(12)
            .fontColor(BeatTheme.TEXT2)

          Column({ space: 0 }) {
            Row() {
              Text('云同步')
                .fontSize(14)
                .fontColor(BeatTheme.TEXT)
              Blank()
              if (this.syncOn) {
                if (this.syncPending > 0) {
                  Text('待同步 ' + this.syncPending + ' 条')
                    .fontSize(13)
                    .fontColor(BeatTheme.TEXT2)
                } else if (this.syncFailed > 0) {
                  Text(this.syncFailed + ' 条失败待修正')
                    .fontSize(13)
                    .fontColor(BeatTheme.RED)
                } else {
                  Text('已开启')
                    .fontSize(13)
                    .fontColor(BeatTheme.TEXT2)
                }
              } else {
                Text('未开启')
                  .fontSize(13)
                  .fontColor(BeatTheme.TEXT2)
              }
            }
            .width('100%')
            .height(44)
            .onClick(() => {
              this.openConsent();
            })
            if (this.syncOn) {
              Divider().color(BeatTheme.BORDER)
              Row() {
                Text('立即同步')
                  .fontSize(14)
                  .fontColor(this.busy ? BeatTheme.TEXT2 : BeatTheme.TEXT)
                Blank()
                Text(this.busy ? '同步中…' : (this.syncPending > 0
                  ? '待同步 ' + this.syncPending + ' 条' : '手动推送'))
                  .fontSize(13)
                  .fontColor(BeatTheme.TEXT2)
              }
              .width('100%')
              .height(44)
              .onClick(() => {
                this.doSyncNow();
              })
              if (this.syncFailed > 0) {
                Divider().color(BeatTheme.BORDER)
                Row() {
                  Text('重试失败项')
                    .fontSize(14)
                    .fontColor(this.busy ? BeatTheme.TEXT2 : BeatTheme.RED)
                  Blank()
                  Text(this.busy ? '重试中…' : this.syncFailed + ' 条失败（被拒/冲突/网络）')
                    .fontSize(13)
                    .fontColor(BeatTheme.TEXT2)
                }
                .width('100%')
                .height(44)
                .onClick(() => {
                  this.doRetryFailed();
                })
              }
              Divider().color(BeatTheme.BORDER)
              Row() {
                Text('同步状态')
                  .fontSize(14)
                  .fontColor(this.busy ? BeatTheme.TEXT2 : BeatTheme.TEXT)
                Blank()
                Text(this.busy ? '查询中…' : '云端对账')
                  .fontSize(13)
                  .fontColor(BeatTheme.TEXT2)
              }
              .width('100%')
              .height(44)
              .onClick(() => {
                this.doSyncStatus();
              })
              Divider().color(BeatTheme.BORDER)
              Row() {
                Text('关闭并清除云端数据')
                  .fontSize(14)
                  .fontColor(this.busy ? BeatTheme.TEXT2 : BeatTheme.RED)
                Blank()
                Text(this.busy ? '清除中…' : '不可恢复')
                  .fontSize(13)
                  .fontColor(BeatTheme.TEXT2)
              }
              .width('100%')
              .height(44)
              .onClick(() => {
                this.confirmClearCloud();
              })
            }
            if (this.debugMode && SHOW_CLOUD_DEBUG) {
              Divider().color(BeatTheme.BORDER)
              Row() {
                Text('云端数据查询（调试）')
                  .fontSize(14)
                  .fontColor(this.busy ? BeatTheme.TEXT2 : BeatTheme.TEXT)
                Blank()
                Text('DAT-01~07')
                  .fontSize(13)
                  .fontColor(BeatTheme.TEXT2)
              }
              .width('100%')
              .height(44)
              .onClick(() => {
                this.cloudDbgShow = true;
              })
            }
            Divider().color(BeatTheme.BORDER)
            Row() {
              Text('数据迁移')
                .fontSize(14)
                .fontColor(this.busy ? BeatTheme.TEXT2 : BeatTheme.TEXT)
              Blank()
              Text(this.busy ? '迁移中…' : this.migLabel)
                .fontSize(13)
                .fontColor(BeatTheme.TEXT2)
            }
            .width('100%')
            .height(44)
            .onClick(() => {
              this.doMigrate();
            })
          }
          .width('100%')
          .padding({ left: 14, right: 14 })
          .backgroundColor(BeatTheme.BG)
          .borderRadius(14)

          Button(this.busy ? '正在切换…' : '切换账号')
            .width('100%')
            .height(44)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(BeatTheme.PRIMARY)
            .backgroundColor(BeatTheme.BG)
            .borderRadius(22)
            .enabled(!this.busy)
            .onClick(() => {
              this.doSwitchAccount();
            })

          Button('退出登录')
            .width('100%')
            .height(44)
            .fontSize(15)
            .fontColor(BeatTheme.TEXT)
            .backgroundColor(BeatTheme.BG)
            .borderRadius(22)
            .enabled(!this.busy)
            .onClick(() => {
              this.confirmLogout();
            })

          Button('注销账号')
            .fontSize(13)
            .height(34)
            .fontColor(BeatTheme.RED)
            .backgroundColor(Color.Transparent)
            .margin({ bottom: 10 })
            .enabled(!this.busy)
            .onClick(() => {
              this.confirmDelete();
            })
        }
        if (this.debugMode) {
          Column({ space: 6 }) {
            Row() {
              Text('调试后端环境')
                .fontSize(14)
                .fontColor(BeatTheme.TEXT)
              Blank()
              Select(this.dbgEnvOptions())
                .selected(this.dbgEnvIdx)
                .value(AccountSheet.DBG_ENV_NAMES[this.dbgEnvIdx])
                .fontColor(BeatTheme.TEXT)
                .font({ size: 13 })
                .height(34)
                .backgroundColor(BeatTheme.CARD)
                .borderRadius(17)
                .onSelect((index: number) => {
                  this.pickDebugEnv(index);
                })
            }
            .width('100%')
            .height(44)
            Text('仅调试证书可见：REMOTE 走 ngrok 隧道联调，PROD 连正式服务器；切换后本次运行内有效')
              .fontSize(11)
              .fontColor(BeatTheme.TEXT2)
              .width('100%')
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 6, bottom: 12 })
          .backgroundColor(BeatTheme.BG)
          .borderRadius(14)
          .alignItems(HorizontalAlign.Start)
        }
      }
      .width('100%')
      .padding({ left: 24, right: 24, top: 16, bottom: this.safeBottom + 28 })
      .alignItems(HorizontalAlign.Center)
      // 折叠屏展开态：账号内容列限宽居中，避免文本行宽过长
      .constraintSize({ maxWidth: BeatBreakpoint.sheetMax() })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor(BeatTheme.CARD)
    .bindSheet($$this.cloudDbgShow, this.cloudDbgBuilder(), {
      detents: [SheetSize.LARGE],
      dragBar: true,
      showClose: true,
      backgroundColor: BeatTheme.CARD
    })
  }
}
