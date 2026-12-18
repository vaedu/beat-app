/**
 * 报表导出工具（EXP-006 / EXP-007 / EXP-008）：
 * - Excel：HTML 表格封装为 .xls（与原型一致，含近 7 天柱状图）
 * - PNG：组件截图 PixelMap 编码为 PNG 写入文件
 * - PDF：组件截图编码为 JPEG 后封装为单页 PDF（无需字体嵌入）
 */
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';

export class BeatReportExport {
  /** HTML 文本转义（Excel 报表单元格） */
  static escapeHtml(s: string): string {
    return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
  }

  /** 选择保存位置并写入文本（Excel HTML） */
  static async saveText(suffix: string, fileName: string, content: string): Promise<boolean> {
    const uri: string = await BeatReportExport.pickSaveUri(fileName);
    if (uri.length === 0) {
      return false;
    }
    const file: fs.File = fs.openSync(uri, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, content);
    } finally {
      fs.closeSync(file);
    }
    return true;
  }

  /** 选择保存位置并写入二进制（PNG / PDF） */
  private static async saveBytes(fileName: string, bytes: ArrayBuffer): Promise<boolean> {
    const uri: string = await BeatReportExport.pickSaveUri(fileName);
    if (uri.length === 0) {
      return false;
    }
    const file: fs.File = fs.openSync(uri, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, bytes);
    } finally {
      fs.closeSync(file);
    }
    return true;
  }

  private static async pickSaveUri(fileName: string): Promise<string> {
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    const opt: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    opt.newFileNames = [fileName];
    const uris: string[] = await docPicker.save(opt);
    if (uris === null || uris === undefined || uris.length === 0) {
      return '';
    }
    return uris[0];
  }

  /** PixelMap → PNG 文件 */
  static async savePng(pixelMap: image.PixelMap, fileName: string): Promise<boolean> {
    const data: ArrayBuffer = await BeatReportExport.pack(pixelMap, 'image/png');
    return BeatReportExport.saveBytes(fileName, data);
  }

  /** PixelMap → 单页 PDF 文件（内部以 JPEG 图像页呈现） */
  static async savePdf(pixelMap: image.PixelMap, fileName: string): Promise<boolean> {
    const jpeg: ArrayBuffer = await BeatReportExport.pack(pixelMap, 'image/jpeg');
    const pdf: ArrayBuffer = BeatReportExport.buildImagePdf(jpeg,
      pixelMap.getImageInfoSync().size.width, pixelMap.getImageInfoSync().size.height);
    return BeatReportExport.saveBytes(fileName, pdf);
  }

  private static async pack(pixelMap: image.PixelMap, format: string): Promise<ArrayBuffer> {
    const packer: image.ImagePacker = image.createImagePacker();
    try {
      const opts: image.PackingOption = { format: format, quality: 95 };
      return await packer.packToData(pixelMap, opts);
    } finally {
      packer.release();
    }
  }

  /** 将 JPEG 字节封装为单页 PDF（页面尺寸 = 图片像素尺寸） */
  private static buildImagePdf(jpeg: ArrayBuffer, width: number, height: number): ArrayBuffer {
    const enc: util.TextEncoder = new util.TextEncoder();
    const chunks: Uint8Array[] = [];
    const offsets: number[] = [];
    let total: number = 0;

    const pushStr = (s: string): void => {
      const b: Uint8Array = enc.encodeInto(s);
      chunks.push(b);
      total += b.length;
    };
    const pushBytes = (b: ArrayBuffer): void => {
      const u: Uint8Array = new Uint8Array(b);
      chunks.push(u);
      total += u.length;
    };
    const beginObj = (no: number): void => {
      offsets[no] = total;
    };

    pushStr('%PDF-1.4\n');
    beginObj(1);
    pushStr('1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n');
    beginObj(2);
    pushStr('2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n');
    beginObj(3);
    pushStr('3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ' + width.toString() + ' ' +
      height.toString() + '] /Resources << /XObject << /Im0 5 0 R >> >> /Contents 4 0 R >>\nendobj\n');

    const content: string = 'q\n' + width.toString() + ' 0 0 ' + height.toString() +
      ' 0 0 cm\n/Im0 Do\nQ\n';
    const contentLen: number = enc.encodeInto(content).length;
    beginObj(4);
    pushStr('4 0 obj\n<< /Length ' + contentLen.toString() + ' >>\nstream\n');
    pushStr(content);
    pushStr('endstream\nendobj\n');

    beginObj(5);
    pushStr('5 0 obj\n<< /Type /XObject /Subtype /Image /Width ' + width.toString() +
      ' /Height ' + height.toString() +
      ' /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length ' +
      jpeg.byteLength.toString() + ' >>\nstream\n');
    pushBytes(jpeg);
    pushStr('\nendstream\nendobj\n');

    const xrefStart: number = total;
    pushStr('xref\n0 6\n');
    pushStr('0000000000 65535 f \n');
    for (let i: number = 1; i <= 5; i++) {
      pushStr(BeatReportExport.pad10(offsets[i]) + ' 00000 n \n');
    }
    pushStr('trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n' + xrefStart.toString() + '\n%%EOF\n');

    const out: Uint8Array = new Uint8Array(total);
    let pos: number = 0;
    chunks.forEach((b: Uint8Array) => {
      out.set(b, pos);
      pos += b.length;
    });
    return out.buffer;
  }

  private static pad10(n: number): string {
    let s: string = n.toString();
    while (s.length < 10) {
      s = '0' + s;
    }
    return s;
  }
}
