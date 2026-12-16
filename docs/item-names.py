"""產生 data/item-names.txt（物品英文名稱 → 繁體中文），給 lib/utils/itemNames.lua 用。

來源：GTNH-Translations（GPL-3.0）的 zh_CN（簡體中文）與 daily-history（英文原文），
依翻譯鍵對上；簡轉繁用下面的字表與詞表（硅維持原字），不用外部套件。

用法（下載與流程見 docs/development.md）：
    python -I docs/item-names.py <zh 目錄> <en 目錄> data/item-names.txt
兩個目錄各有 map.tsv（每行：本機檔名<TAB>原始路徑）與下載的語言檔。
"""
import sys, re, os, collections
PAIRS = """
丝絲 两兩 严嚴 丛叢 东東 专專 业業 个個 丰豐 临臨 为為 乌烏 乐樂 乔喬 书書 乱亂 云雲 亚亞 产產 亲親 亿億 仅僅 仆僕 从從 仑侖 仓倉
们們 价價 优優 会會 伞傘 伟偉 传傳 伤傷 伦倫 伪偽 体體 余餘 侦偵 侧側 储儲 倾傾 偿償 儿兒 兰蘭 关關 兴興 兹茲 养養 兽獸 内內 册冊
写寫 军軍 农農 冲衝 决決 冻凍 净淨 凄淒 准準 凉涼 减減 凛凜 凤鳳 凯凱 击擊 凿鑿 划劃 则則 刚剛 创創 删刪 别別 剂劑 剑劍 剧劇 务務
动動 励勵 劳勞 势勢 勋勳 匀勻 区區 华華 单單 卢盧 卤鹵 卫衛 却卻 厂廠 压壓 厨廚 参參 双雙 发發 变變 叠疊 叶葉 号號 后後 吗嗎 启啟
员員 呐吶 响響 唤喚 啸嘯 喷噴 嚣囂 团團 园園 围圍 国國 图圖 圆圓 圣聖 场場 坏壞 块塊 坚堅 坛壇 坠墜 垫墊 埚堝 堕墮 墙牆 壮壯 声聲
壳殼 壶壺 处處 备備 复復 够夠 头頭 夸誇 夹夾 奖獎 奥奧 娇嬌 婴嬰 学學 宁寧 实實 宝寶 审審 宫宮 宽寬 对對 寻尋 导導 寿壽 将將 尔爾
尘塵 尽盡 层層 属屬 屉屜 屿嶼 岗崗 岛島 岭嶺 峦巒 币幣 师師 帐帳 帘簾 帜幟 带帶 帧幀 帮幫 干乾 并並 广廣 庄莊 庆慶 库庫 应應 庙廟
废廢 开開 异異 弃棄 张張 弥彌 弯彎 弹彈 强強 当當 录錄 径徑 忆憶 态態 总總 恶惡 悬懸 惊驚 惧懼 惯慣 愤憤 懒懶 戏戲 战戰 户戶 扩擴
扫掃 扬揚 扰擾 执執 抛拋 护護 报報 拟擬 拣揀 拥擁 拦攔 择擇 挞撻 挡擋 挤擠 损損 换換 捣搗 捞撈 据據 掷擲 掺摻 搅攪 携攜 摄攝 摆擺
摇搖 摊攤 撑撐 敌敵 数數 斋齋 斓斕 断斷 无無 旧舊 时時 显顯 晓曉 晕暈 暂暫 术術 朴樸 机機 杀殺 杂雜 权權 杆桿 条條 来來 杨楊 极極
构構 枢樞 枣棗 枥櫪 枪槍 柜櫃 柠檸 栅柵 标標 栈棧 栏欄 树樹 样樣 桤榿 桥橋 桦樺 桨槳 桩樁 梦夢 检檢 棱稜 楼樓 榄欖 榈櫚 榉櫸 樱櫻
橼櫞 欢歡 欧歐 残殘 毁毀 毕畢 毡氈 气氣 氢氫 氩氬 汇匯 汉漢 汤湯 没沒 沥瀝 泞濘 泪淚 泻瀉 泽澤 洁潔 洒灑 浅淺 浆漿 浇澆 浊濁 测測
浓濃 涂塗 涌湧 涡渦 涤滌 润潤 渊淵 渍漬 渎瀆 渔漁 渗滲 温溫 湿濕 溅濺 滚滾 滞滯 满滿 滤濾 滩灘 潜潛 灭滅 灯燈 灵靈 灿燦 炉爐 炖燉
炝熗 点點 炼煉 烁爍 烂爛 烛燭 烟煙 烧燒 烩燴 烬燼 热熱 焖燜 爱愛 牵牽 牺犧 状狀 独獨 狱獄 猎獵 猕獼 献獻 猪豬 猫貓 玛瑪 环環 现現
琼瓊 瓮甕 瓯甌 电電 画畫 疗療 疯瘋 痹痺 监監 盐鹽 盖蓋 盗盜 盘盤 着著 矾礬 矿礦 码碼 砖磚 砜碸 砺礪 砾礫 础礎 硕碩 碱鹼 礼禮 祷禱
离離 种種 积積 称稱 秽穢 稳穩 窝窩 窥窺 竖豎 竞競 笋筍 笔筆 笼籠 筑築 筛篩 签簽 简簡 篮籃 篱籬 类類 紧緊 纠糾 红紅 纤纖 约約 级級
纪紀 纯純 纱紗 纳納 纵縱 纸紙 纹紋 纺紡 纽紐 线線 绀紺 练練 组組 细細 织織 终終 经經 绑綁 绒絨 结結 绕繞 绘繪 给給 络絡 绝絕 统統
绢絹 绣繡 继繼 绪緒 续續 绯緋 绳繩 维維 绵綿 绸綢 绽綻 绿綠 缀綴 缆纜 缎緞 缓緩 缔締 缕縷 编編 缘緣 缚縛 缟縞 缠纏 缩縮 缰韁 网網
罗羅 联聯 聪聰 肠腸 肿腫 胀脹 胁脅 胆膽 胫脛 胶膠 脉脈 脏臟 脑腦 脚腳 脱脫 腌醃 腾騰 舰艦 舱艙 艳豔 艺藝 节節 芜蕪 芦蘆 苇葦 苋莧
苍蒼 苏蘇 苹蘋 范範 茎莖 茧繭 荆荊 荚莢 荠薺 荡蕩 荧熒 药藥 莱萊 莲蓮 获獲 莹瑩 萝蘿 萤螢 营營 萨薩 葱蔥 蓝藍 蓟薊 蔷薔 蕴蘊 虚虛
虫蟲 虱蝨 虾蝦 蚀蝕 蚁蟻 蛊蠱 蛮蠻 蜡蠟 蝉蟬 螨蟎 补補 装裝 袜襪 裤褲 见見 观觀 规規 视視 觉覺 触觸 计計 认認 议議 讯訊 记記 讲講
许許 论論 设設 访訪 证證 诅詛 识識 诊診 译譯 试試 诗詩 诚誠 话話 诞誕 诡詭 该該 语語 误誤 诱誘 说說 请請 诸諸 诺諾 读讀 谁誰 调調
谍諜 谐諧 谜謎 谢謝 谣謠 谱譜 贝貝 负負 财財 贤賢 败敗 货貨 质質 贪貪 贫貧 购購 贮貯 贴貼 贵貴 贸貿 费費 贼賊 资資 赏賞 赛賽 赝贗
赞讚 赠贈 跃躍 踪蹤 车車 轧軋 轨軌 转轉 轮輪 软軟 轴軸 轻輕 载載 较較 辅輔 辉輝 辊輥 辐輻 辑輯 输輸 辙轍 辞辭 边邊 达達 迁遷 过過
运運 还還 这這 进進 远遠 连連 迟遲 迹跡 适適 选選 逊遜 递遞 逻邏 遗遺 遥遙 邮郵 邻鄰 郁鬱 酱醬 酿釀 释釋 里裡 鉴鑑 錾鏨 针針 钉釘
钆釓 钇釔 钋釙 钌釕 钍釷 钐釤 钒釩 钓釣 钔鍆 钕釹 钙鈣 钚鈽 钛鈦 钝鈍 钟鐘 钠鈉 钡鋇 钢鋼 钥鑰 钨鎢 钩鉤 钪鈧 钫鍅 钬鈥 钮鈕 钯鈀
钳鉗 钴鈷 钵缽 钷鉕 钻鑽 钼鉬 钽鉭 钾鉀 铀鈾 铁鐵 铂鉑 铃鈴 铅鉛 铈鈰 铊鉈 铋鉍 铌鈮 铍鈹 铑銠 铒鉺 铕銪 铛鐺 铜銅 铝鋁 铟銦 铠鎧
铥銩 铪鉿 铬鉻 铭銘 铯銫 铱銥 铲鏟 铵銨 银銀 铷銣 铸鑄 铹鐒 铺鋪 铼錸 铽鋱 链鏈 铿鏗 销銷 锁鎖 锂鋰 锄鋤 锅鍋 锆鋯 锇鋨 锈鏽 锉銼
锌鋅 锎鉲 锏鐧 锑銻 锔鋦 锕錒 锗鍺 锘鍩 错錯 锚錨 锝鎝 锡錫 锢錮 锤錘 锥錐 锦錦 锫錇 锭錠 键鍵 锯鋸 锰錳 锶鍶 锹鍬 锻鍛 锿鑀 镀鍍
镁鎂 镃鎡 镄鐨 镅鎇 镆鏌 镇鎮 镉鎘 镍鎳 镎錼 镐鎬 镓鎵 镖鏢 镜鏡 镝鏑 镣鐐 镤鏷 镥鎦 镧鑭 镨鐠 镭鐳 镯鐲 镰鐮 镱鐿 镴鑞 镶鑲 长長
门門 闪閃 闭閉 问問 闲閒 间間 闷悶 闸閘 闹鬧 阀閥 阁閣 阐闡 队隊 阳陽 阴陰 阵陣 阶階 际際 陆陸 陈陳 险險 陨隕 随隨 隐隱 难難 雏雛
雾霧 霉黴 静靜 韧韌 韦韋 页頁 顶頂 项項 顺順 须須 顾顧 顿頓 颂頌 预預 颅顱 领領 颌頜 频頻 颗顆 题題 颜顏 颠顛 风風 飘飄 飞飛 饥飢
饪飪 饭飯 饮飲 饯餞 饰飾 饱飽 饲飼 饵餌 饶饒 饼餅 饿餓 馅餡 馆館 馈饋 馏餾 馒饅 馔饌 驱驅 驳駁 驹駒 驻駐 验驗 骑騎 骗騙 骥驥 髅髏
魇魘 鱼魚 鱿魷 鲁魯 鲈鱸 鲜鮮 鲤鯉 鲶鯰 鲷鯛 鲸鯨 鳀鯷 鳄鱷 鳍鰭 鳗鰻 鳞鱗 鳟鱒 鸟鳥 鸡雞 鸢鳶 鸣鳴 鸦鴉 鸭鴨 鸮鴞 鸿鴻 鹃鵑 鹅鵝
鹌鵪 鹑鶉 鹤鶴 鹰鷹 麦麥 黄黃 齐齊 齿齒 龄齡 龙龍 龟龜 与與 万萬 么麼 义義 仪儀 采採 姜薑 尸屍 咸鹹 酰醯 鿏䥑 鿔鎶
"""
CHAR = {}
for tok in PAIRS.split():
    assert len(tok) == 2, tok
    CHAR[tok[0]] = tok[1]
# 一對多的字：預設照上表，以下詞照詞的寫法（先換詞再換字）
PHRASES = {
 "头发":"頭髮","毛发":"毛髮","发型":"髮型","皇后":"皇后","王后":"王后","天后":"天后",
 "树干":"樹幹","主干":"主幹","干扰":"干擾","干涉":"干涉","骨干":"骨幹","枝干":"枝幹",
 "复合":"複合","复制":"複製","复杂":"複雜","重复":"重複","复眼":"複眼","复数":"複數","反复":"反覆",
 "战斗":"戰鬥","格斗":"格鬥","决斗":"決鬥","斗争":"鬥爭",
 "制作":"製作","制造":"製造","制品":"製品","制成":"製成","精制":"精製","预制":"預製","压制":"壓製","炼制":"煉製",
 "腌制":"醃製","调制":"調製","烹制":"烹製","烤制":"烤製","熏制":"燻製","酿制":"釀製","绘制":"繪製","特制":"特製",
 "锻制":"鍛製","铸制":"鑄製","自制":"自製","制剂":"製劑","制冰":"製冰",
 "防御":"防禦","抵御":"抵禦",
 "面粉":"麵粉","面包":"麵包","面团":"麵團","面条":"麵條","拉面":"拉麵","意面":"義麵","面糊":"麵糊",
 "手表":"手錶","精致":"精緻","公里":"公里","谷物":"穀物","稻谷":"稻穀","谷粒":"穀粒","肮脏":"骯髒",
 "胡须":"鬍鬚","胡子":"鬍子","冲洗":"沖洗","冲泡":"沖泡","批准":"批准","准许":"准許",
}
KEEP = set("硅")
def convert(text):
    out = []
    i = 0
    keys = sorted(PHRASES, key=len, reverse=True)
    while i < len(text):
        for k in keys:
            if text.startswith(k, i):
                out.append(PHRASES[k]); i += len(k); break
        else:
            ch = text[i]
            out.append(ch if ch in KEEP else CHAR.get(ch, ch)); i += 1
    return "".join(out)


def parse(path):
    d = {}
    for line in open(path, encoding='utf-8', errors='replace'):
        line = line.strip()
        if line.startswith('S:'):
            line = line[2:]
        if not line or line.startswith('#') or '=' not in line:
            continue
        k, v = line.split('=', 1)
        d[k.strip()] = v.strip()
    return d


def load(folder):
    out = {}
    for row in open(os.path.join(folder, 'map.tsv'), encoding='utf-8'):
        name, _ = row.rstrip('\n').split('\t')
        for k, v in parse(os.path.join(folder, name)).items():
            out.setdefault(k, v)
    return out


def main(zh_dir, en_dir, out):
    zh, en = load(zh_dir), load(en_dir)
    cjk = re.compile('[\u3400-\u9fff]')
    clean = lambda s: s.replace('\t', ' ').replace('\n', ' ').strip()
    pairs = collections.defaultdict(collections.Counter)
    for k, ev in en.items():
        zv = zh.get(k)
        # 物品是 *.name；流體（AE2 的流體樣板顯示流體名稱）多是 fluid.* 沒有 .name
        if (k.endswith('.name') or k.startswith('fluid.')) and zv and cjk.search(zv) and ev and '%' not in ev and '§' not in ev:
            pairs[clean(ev)][clean(zv)] += 1
    names = {e: convert(c.most_common(1)[0][0]) for e, c in pairs.items()}
    names = {e: z for e, z in names.items() if e and z and e != z}
    prefixes, materials = {}, {}
    for k, ev in en.items():
        zv = zh.get(k)
        if not zv or not cjk.search(zv):
            continue
        if k.startswith('gt.oreprefix.') and ev.count('%s') == 1 and zv.count('%s') == 1:
            prefixes[clean(ev)] = convert(clean(zv))
        elif k.startswith('Material.') and clean(ev):
            materials[clean(ev)] = convert(clean(zv))
    with open(out, 'w', encoding='utf-8', newline='\n') as f:
        f.write('# Daedalus 物品名稱對照：英文\t繁體中文。由 GTNH-Translations（GPL-3.0）的 zh_CN 與英文原文依翻譯鍵對上，再簡轉繁（硅維持原字）。docs/item-names.py 產生。\n')
        f.write('# 段落：@prefixes GT 前綴樣式（%s 是材料）、@materials GT 材料、@names 物品名稱（依英文排序）\n')
        for title, table in (('prefixes', prefixes), ('materials', materials), ('names', names)):
            f.write('@' + title + '\n')
            for e in sorted(table):
                f.write(e + '\t' + table[e] + '\n')
    print(len(names), len(prefixes), len(materials), os.path.getsize(out))


if __name__ == '__main__':
    main(*sys.argv[1:4])
