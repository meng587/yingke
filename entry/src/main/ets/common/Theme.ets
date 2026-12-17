/** 一套主色：id 用于持久化，main 主色，light 亮态 */
export class AccentPal {
  id: string;
  name: string;
  main: string;
  light: string;

  constructor(id: string, name: string, main: string, light: string) {
    this.id = id;
    this.name = name;
    this.main = main;
    this.light = light;
  }
}

/** 一套风格令牌：底色、层级、文字、描边、强调色 */
export class StylePal {
  id: string;
  name: string;
  desc: string;
  bg: string;
  bg2: string;
  card: string;
  card2: string;
  line: string;
  line2: string;
  sunken: string;
  text: string;
  sub: string;
  dim: string;
  dim2: string;
  green: string;
  amber: string;
  red: string;
  /** 主色按钮上的文字色 */
  onAccent: string;
  /** 非空表示该风格固定主色，不再跟随主色选择 */
  fixedAccent: string;
  fixedAccent2: string;
  /** 是否为深底风格（决定磨砂、状态栏、投影、图标底座的走向） */
  dark: boolean;

  constructor(id: string, name: string, desc: string,
              bg: string, bg2: string, card: string, card2: string,
              line: string, line2: string, sunken: string,
              text: string, sub: string, dim: string, dim2: string,
              green: string, amber: string, red: string, onAccent: string,
              fixedAccent: string, fixedAccent2: string, dark: boolean) {
    this.id = id;
    this.name = name;
    this.desc = desc;
    this.bg = bg;
    this.bg2 = bg2;
    this.card = card;
    this.card2 = card2;
    this.line = line;
    this.line2 = line2;
    this.sunken = sunken;
    this.text = text;
    this.sub = sub;
    this.dim = dim;
    this.dim2 = dim2;
    this.green = green;
    this.amber = amber;
    this.red = red;
    this.onAccent = onAccent;
    this.fixedAccent = fixedAccent;
    this.fixedAccent2 = fixedAccent2;
    this.dark = dark;
  }
}

export class Theme {
  /** 三套风格：深蓝夜（原版）、杂志米白（B）、宣纸朱红（E） */
  static readonly styles: StylePal[] = [
    new StylePal('night', '深蓝夜', '冷调深底 + 可换主色',
      '#0B0E15', '#070910', '#161B24', '#1B2230',
      '#242C38', '#333C4A', '#10141C',
      '#F2F3F7', '#969CAD', '#767E8E', '#5C6373',
      '#2ED3A0', '#FF8A3D', '#FF5A5A', '#0B0E15',
      '', '', true),
    new StylePal('mag', '杂志米白', '米白纸感 + 墨绿 + 细金线',
      '#F6F3EC', '#EFE8DA', '#FFFFFF', '#FBF7EE',
      '#E6DBC6', '#D9C9A8', '#F1EADC',
      '#1C2B24', '#4F5D55', '#5E6C63', '#6E7C74',
      '#2F6B4F', '#A9761F', '#B23A2E', '#F6F3EC',
      '#1C2B24', '#2F463B', false),
    new StylePal('paper', '宣纸朱红', '宣纸暖底 + 朱砂 + 墨字',
      '#F3EDE1', '#E9DCC4', '#FDF9F0', '#F7F0E1',
      '#E0D2B8', '#CBB48C', '#EFE4CE',
      '#2A2118', '#5E4F3E', '#6E5F4B', '#7C6C55',
      '#4A6B4F', '#B0762A', '#A8322A', '#FDF6E9',
      '#A8322A', '#C2543F', false),
    new StylePal('amber', '深色暖金', '暖黑夜色 + 香槟金 + 哑光卡面',
      '#14100C', '#0E0B08', '#1E1813', '#241C15',
      '#33281D', '#46382A', '#191410',
      '#F3EADC', '#B6A48D', '#8C7C68', '#6D6053',
      '#4FA97E', '#D9A24A', '#E0614A', '#1A1206',
      '#D9A24A', '#E8C079', true)
  ];

  /** 四套可选主色，顺序即设置页里的排列（风格固定主色时不生效） */
  static readonly palettes: AccentPal[] = [
    new AccentPal('gold', '琥珀金', '#F0A93B', '#FFC766'),
    new AccentPal('teal', '青竹', '#1FC7A6', '#5FE3C6'),
    new AccentPal('blue', '电蓝', '#3B7BF6', '#78A5FF'),
    new AccentPal('mag', '品红', '#FF2C55', '#FF5C7C')
  ];

  static styleKey(): string {
    const k: string | undefined = AppStorage.get<string>('styleKey');
    if (k === undefined || k === null || k.length === 0) {
      return 'night';
    }
    return k;
  }

  static style(): StylePal {
    const k: string = Theme.styleKey();
    for (let i = 0; i < Theme.styles.length; i++) {
      if (Theme.styles[i].id === k) {
        return Theme.styles[i];
      }
    }
    return Theme.styles[0];
  }

  static accentKey(): string {
    const k: string | undefined = AppStorage.get<string>('accentKey');
    if (k === undefined || k === null || k.length === 0) {
      return 'gold';
    }
    return k;
  }

  static pal(): AccentPal {
    const k: string = Theme.accentKey();
    for (let i = 0; i < Theme.palettes.length; i++) {
      if (Theme.palettes[i].id === k) {
        return Theme.palettes[i];
      }
    }
    return Theme.palettes[0];
  }

  /** 该风格是否固定主色（固定时主色选择不生效） */
  static accentLocked(): boolean {
    return Theme.style().fixedAccent.length > 0;
  }

  static get bg(): string {
    return Theme.style().bg;
  }

  static get bg2(): string {
    return Theme.style().bg2;
  }

  static get card(): string {
    return Theme.style().card;
  }

  static get card2(): string {
    return Theme.style().card2;
  }

  static get line(): string {
    return Theme.style().line;
  }

  static get line2(): string {
    return Theme.style().line2;
  }

  static get sunken(): string {
    return Theme.style().sunken;
  }

  static get text(): string {
    return Theme.style().text;
  }

  static get sub(): string {
    return Theme.style().sub;
  }

  static get dim(): string {
    return Theme.style().dim;
  }

  static get dim2(): string {
    return Theme.style().dim2;
  }

  static get green(): string {
    return Theme.style().green;
  }

  static get amber(): string {
    return Theme.style().amber;
  }

  static get red(): string {
    return Theme.style().red;
  }

  /** 主色按钮上的文字色 */
  static get onAccent(): string {
    return Theme.style().onAccent;
  }

  static get accent(): string {
    const fixed: string = Theme.style().fixedAccent;
    if (fixed.length > 0) {
      return fixed;
    }
    return Theme.pal().main;
  }

  static get accent2(): string {
    const fixed: string = Theme.style().fixedAccent2;
    if (fixed.length > 0) {
      return fixed;
    }
    return Theme.pal().light;
  }

  /** 取主色的低透明度版本，alpha 传两位十六进制，如 '33' */
  static tint(alpha: string): string {
    return '#' + alpha + Theme.accent.substring(1);
  }

  /** 是否为深底风格（浅底风格需要反过来处理玻璃、状态栏、投影） */
  static get dark(): boolean {
    return Theme.style().dark;
  }

  /** 悬空 dock 的底色：深色磨砂半透明，浅色纸面近乎不透明 */
  static get glass(): string {
    return Theme.dark ? '#C4000000' : '#F7FFFFFF';
  }

  /** dock 描边：深色用极淡白线，浅色用该风格自己的细线 */
  static get hairline(): string {
    return Theme.dark ? '#1FFFFFFF' : Theme.style().line;
  }

  /** dock 投影：浅底上投影要收住，否则发脏 */
  static get dockShadow(): string {
    return Theme.dark ? '#73000000' : '#127A6A4A';
  }

  /** 强调色的浅底块：深色风格用半透明主色，浅色风格用纸感底（否则一片脏灰） */
  static soft(alpha: string): string {
    if (Theme.dark) {
      return Theme.tint(alpha);
    }
    return Theme.style().sunken;
  }

  /** 方形字标（「映」）的底色：浅色风格直接压一块实心强调色 */
  static get markBg(): string {
    return Theme.style().fixedAccent.length > 0 ? Theme.accent : Theme.tint('33');
  }

  /** 方形字标的字色 */
  static get markFg(): string {
    return Theme.style().fixedAccent.length > 0 ? Theme.onAccent : Theme.accent;
  }

  /** 图标底座：图标是白色线条图，浅色风格下要压深底才看得见 */
  static get iconPlate(): string {
    if (Theme.dark) {
      return Theme.soft('3A');
    }
    /* 宣纸风用深赭红：与朱红同族、又不至于满屏高饱和红块；白图标仍清晰 */
    if (Theme.styleKey() === 'paper') {
      return '#7A3327';
    }
    return Theme.accent;
  }

  /** 主按钮填充色：浅色风格用实心主色；深色风格压一档，避免大块亮色压屏 */
  static get solid(): string {
    const sk: string = Theme.styleKey();
    if (sk === 'amber') {
      return '#C99A46';
    }
    return Theme.accent;
  }

  static get pink(): string {
    return Theme.accent;
  }
}

/** 功能图标语义色：不同用途用不同色相，深色底取亮色、浅色底取深色保证对比度 */
export class IconColor {
  private static pick(dark: string, light: string): string {
    return Theme.dark ? dark : light;
  }

  /** 给颜色加透明度前缀，如 alpha='26' → #26RRGGBB */
  static tint(hex: string, alpha: string): string {
    if (hex.length < 7) {
      return hex;
    }
    return '#' + alpha + hex.substring(1);
  }

  /** 工具页各工具：剪辑蓝 / 裁剪青 / 拼接紫 / 去水印金 / 压缩绿 / 转封装湖蓝 / 音频粉 / 封面珊瑚 */
  static tool(kind: string): string {
    if (kind === 'edit') {
      return IconColor.pick('#6E9DFF', '#2F5FE0');
    }
    if (kind === 'crop') {
      return IconColor.pick('#45CCD6', '#0E8794');
    }
    if (kind === 'concat') {
      return IconColor.pick('#AA8CFF', '#6B4BD8');
    }
    if (kind === 'water') {
      return IconColor.pick('#F5BC55', '#B4740F');
    }
    if (kind === 'compress') {
      return IconColor.pick('#46D69E', '#148457');
    }
    if (kind === 'remux') {
      return IconColor.pick('#56C7EC', '#147EA6');
    }
    if (kind === 'audio') {
      return IconColor.pick('#FF86BD', '#BE3977');
    }
    return IconColor.pick('#FFA078', '#BF4E27');
  }

  /** 内容类别标识：长视频紫 / 短视频玫红 / 图文绿 / 中长视频蓝 */
  static content(kind: string): string {
    if (kind === 'short') {
      return IconColor.pick('#FF6B9D', '#C9346A');
    }
    if (kind === 'image') {
      return IconColor.pick('#46D69E', '#148457');
    }
    if (kind === 'mid') {
      return IconColor.pick('#56C7EC', '#147EA6');
    }
    return IconColor.pick('#9B86FF', '#5A48D6');
  }

  /** 编辑器底部工具坞：剪辑蓝 / 音频绿 / 文本金 / 贴纸粉 / 画中画紫 / 特效青 */
  static dock(kind: number): string {
    if (kind === 1) {
      return '#5AD9A0';
    }
    if (kind === 2) {
      return '#F5C05A';
    }
    if (kind === 3) {
      return '#FF86C0';
    }
    if (kind === 4) {
      return '#B79CFF';
    }
    if (kind === 5) {
      return '#5CD6E8';
    }
    return '#73A2FF';
  }
}

export class PlatformStyle {
  static color(key: string): string {
    if (key === 'douyin') {
      return '#FF2C55';
    }
    if (key === 'xhs') {
      return '#FF2442';
    }
    if (key === 'kuaishou') {
      return '#F2681C';
    }
    if (key === 'bilibili') {
      return '#FB7299';
    }
    if (key === 'weibo') {
      return '#D9822B';
    }
    if (key === 'twitter') {
      return '#1D9BF0';
    }
    if (key === 'tumblr') {
      return '#35465C';
    }
    if (key === 'xigua') {
      return '#22C55E';
    }
    if (key === 'youtube') {
      return '#FF0033';
    }
    if (key === 'csdn') {
      return '#FC5531';
    }
    return '#FF2C55';
  }
}

export class Fmt {
  static size(bytes: number): string {
    if (bytes <= 0) {
      return '0 B';
    }
    const u: string[] = ['B', 'KB', 'MB', 'GB', 'TB'];
    let v: number = bytes;
    let i: number = 0;
    while (v >= 1024 && i < u.length - 1) {
      v = v / 1024;
      i++;
    }
    return (i === 0 ? v.toFixed(0) : v.toFixed(1)) + ' ' + u[i];
  }

  static secs(s: number): string {
    if (s <= 0) {
      return '00:00';
    }
    const m: number = Math.floor(s / 60);
    const r: number = Math.floor(s % 60);
    const mm: string = m < 10 ? '0' + m : '' + m;
    const ss: string = r < 10 ? '0' + r : '' + r;
    return mm + ':' + ss;
  }

  static time(ts: number): string {
    const d: Date = new Date(ts);
    const pad = (n: number): string => n < 10 ? '0' + n : '' + n;
    return pad(d.getMonth() + 1) + '-' + pad(d.getDate()) + ' ' + pad(d.getHours()) + ':' + pad(d.getMinutes());
  }
}