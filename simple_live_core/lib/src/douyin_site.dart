import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/convert_helper.dart';
import 'package:simple_live_core/src/common/core_error.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/scripts/douyin_sign.dart';

class DouyinSite implements LiveSite {
  @override
  String id = "douyin";

  @override
  String name = "抖音";

  @override
  LiveDanmaku getDanmaku() => DouyinDanmaku();

  /// 浏览器标识统一从这里取值，保证 UA 与请求参数里的 browser_* 一致。
  static const String kBrowserName = "Edge";
  static const String kBrowserVersion = "125.0.0.0";

  static const String kDefaultUserAgent =
      "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/$kBrowserVersion Safari/537.36 "
      "Edg/$kBrowserVersion";

  static const String kDefaultReferer = "https://live.douyin.com";

  static const String kDefaultAuthority = "live.douyin.com";

  /// 会话级 ttwid：不再使用内置的固定 ttwid，改为每个会话向抖音注册一个。
  String? _sessionTtwid;
  Future<String>? _sessionTtwidFuture;

  /// 网页版「更多直播」滚动加载使用的 max_time 游标。
  /// 首次请求用当前时间，后续请求用上一次响应 extra.max_time。
  int _recommendMaxTime = 0;

  /// 时间游标仍可能返回少量已出现过的直播间，网页端同样按房间号去重。
  /// 第一页（含刷新/切回主页）会重置。
  final Set<String> _recommendRoomIds = <String>{};

  /// 用户设置的 cookie
  String cookie = "";

  void _logDebug(String msg) {
    // 同时使用 print 和 CoreLog 确保日志输出
    print("[Douyin] $msg");
    CoreLog.d("[Douyin] $msg");
  }

  /// 只保留 ttwid，避免把账号态字段发给直播/分类接口触发风控。
  static String? extractTtwid(String source) {
    for (final part in source.split(';')) {
      final item = part.trim();
      final index = item.indexOf('=');
      if (index <= 0) {
        continue;
      }
      final key = item.substring(0, index).trim().toLowerCase();
      final value = item.substring(index + 1).trim();
      if (key == 'ttwid' && value.isNotEmpty) {
        return 'ttwid=$value';
      }
    }
    return null;
  }

  /// 获取本会话使用的 ttwid。
  /// 用户自定义 ttwid 优先；否则按会话注册，避免所有用户共用一个硬编码值。
  Future<String> _getSessionTtwid() async {
    final userTtwid = extractTtwid(cookie.trim());
    if (userTtwid != null) {
      return userTtwid;
    }

    final cached = _sessionTtwid;
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }

    final pending = _sessionTtwidFuture;
    if (pending != null) {
      return pending;
    }

    final future = _registerSessionTtwid();
    _sessionTtwidFuture = future;
    try {
      final ttwid = await future;
      if (ttwid.isNotEmpty) {
        _sessionTtwid = ttwid;
      }
      return ttwid;
    } finally {
      _sessionTtwidFuture = null;
    }
  }

  /// 向抖音注册一个新的 ttwid。失败时退回到首页 HEAD 请求下发的 ttwid。
  Future<String> _registerSessionTtwid() async {
    try {
      final response = await HttpClient.instance.dio.post(
        "https://ttwid.bytedance.com/ttwid/union/register/",
        data: {
          "region": "cn",
          "aid": 6383,
          "needFid": false,
          "service": "live.douyin.com",
          "migrate_info": {"tier": "", "from_model": "pc"},
        },
        options: Options(
          contentType: Headers.jsonContentType,
          headers: {"User-Agent": kDefaultUserAgent},
        ),
      );
      final ttwid = _ttwidFromSetCookie(response.headers["set-cookie"]);
      if (ttwid != null) {
        return ttwid;
      }
    } catch (e) {
      CoreLog.error(e);
    }

    try {
      final response = await HttpClient.instance.head(
        kDefaultReferer,
        header: {"User-Agent": kDefaultUserAgent},
      );
      final ttwid = _ttwidFromSetCookie(response.headers["set-cookie"]);
      if (ttwid != null) {
        return ttwid;
      }
    } catch (e) {
      CoreLog.error(e);
    }

    _logDebug("未能注册 ttwid，本次请求将不带 Cookie");
    return "";
  }

  static String? _ttwidFromSetCookie(Object? values) {
    if (values is Iterable) {
      for (final item in values) {
        final ttwid = extractTtwid(item.toString());
        if (ttwid != null) {
          return ttwid;
        }
      }
      return null;
    }
    if (values != null) {
      return extractTtwid(values.toString());
    }
    return null;
  }

  /// 安全取抖音图片地址：未开播时主播信息里不一定有 cover/avatar 结构。
  static String firstUrlFrom(dynamic value) {
    if (value is Map) {
      final urls = value["url_list"];
      if (urls is List && urls.isNotEmpty) {
        return urls.first.toString();
      }
      return "";
    }
    if (value is List && value.isNotEmpty) {
      return value.first.toString();
    }
    return value is String ? value : "";
  }

  /// 分类/直播/播放接口只带最小 ttwid；搜索等需要登录态的接口用完整 Cookie。
  Future<Map<String, dynamic>> getRequestHeaders({
    bool includeFullCookie = false,
  }) async {
    final savedCookie = cookie.trim();
    final sessionTtwid = await _getSessionTtwid();
    final cookieValue = includeFullCookie
        ? (savedCookie.isNotEmpty ? savedCookie : sessionTtwid)
        : sessionTtwid;
    // 每次返回新的 header，避免外部修改后污染后续请求。
    return {
      "Authority": kDefaultAuthority,
      "Referer": kDefaultReferer,
      "User-Agent": kDefaultUserAgent,
      "cookie": cookieValue,
    };
  }

  @override
  Future<List<LiveCategory>> getCategores() async {
    List<LiveCategory> categories = [];
    var result = await HttpClient.instance.getText(
      "https://live.douyin.com/",
      queryParameters: {},
      header: await getRequestHeaders(),
    );

    final renderDataJson = _extractCategoryRenderData(result);

    for (var item in renderDataJson["categoryData"]) {
      List<LiveSubCategory> subs = [];
      var id = '${item["partition"]["id_str"]},${item["partition"]["type"]}';
      for (var subItem in item["sub_partition"]) {
        var subCategory = LiveSubCategory(
          id: '${subItem["partition"]["id_str"]},${subItem["partition"]["type"]}',
          name: asT<String?>(subItem["partition"]["title"]) ?? "",
          parentId: id,
          pic: "",
        );
        subs.add(subCategory);
      }

      var category = LiveCategory(
        children: subs,
        id: id,
        name: asT<String?>(item["partition"]["title"]) ?? "",
      );
      subs.insert(
        0,
        LiveSubCategory(
          id: category.id,
          name: category.name,
          parentId: category.id,
          pic: "",
        ),
      );
      categories.add(category);
    }
    return categories;
  }

  Map<String, dynamic> _extractCategoryRenderData(String html) {
    const marker = r'\"categoryData\":';
    final markerIndex = html.indexOf(marker);
    if (markerIndex < 0) {
      throw CoreError("抖音分类数据解析失败");
    }
    final arrayStart = html.indexOf("[", markerIndex);
    if (arrayStart < 0) {
      throw CoreError("抖音分类数据解析失败");
    }
    final escapedArray = _extractEscapedJsonArray(html, arrayStart);
    final normalizedJson = '{"categoryData":$escapedArray}'
        .replaceAll(r'\"', '"')
        .replaceAll(r"\/", "/")
        .replaceAll(r"\\", "\\");
    return json.decode(normalizedJson) as Map<String, dynamic>;
  }

  String _extractEscapedJsonArray(String source, int startIndex) {
    final buffer = StringBuffer();
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = startIndex; i < source.length; i++) {
      final char = source[i];
      buffer.write(char);
      if (escaped) {
        escaped = false;
        continue;
      }
      if (char == "\\") {
        escaped = true;
        continue;
      }
      if (char == '"') {
        inString = !inString;
        continue;
      }
      if (inString) {
        continue;
      }
      if (char == "[") {
        depth += 1;
      } else if (char == "]") {
        depth -= 1;
        if (depth == 0) {
          return buffer.toString();
        }
      }
    }
    throw CoreError("抖音分类数据解析失败");
  }

  List _resolveCategoryRoomData(dynamic result) {
    if (result is Map && result["status_code"] == 444) {
      throw CoreError("", statusCode: 444);
    }
    if (result is! Map) {
      throw CoreError("抖音分类接口返回异常");
    }
    final data = result["data"];
    if (data is! Map) {
      throw CoreError("抖音分类接口返回异常，可能已触发访问限制");
    }
    final rooms = data["data"];
    if (rooms is! List) {
      throw CoreError("抖音分类接口返回异常，可能已触发访问限制");
    }
    return rooms;
  }

  @override
  Future<LiveCategoryResult> getCategoryRooms(
    LiveSubCategory category, {
    int page = 1,
  }) async {
    var ids = category.id.split(',');
    var partitionId = ids[0];
    var partitionType = ids[1];

    String serverUrl =
        "https://live.douyin.com/webcast/web/partition/detail/room/v2/";
    var uri = Uri.parse(serverUrl).replace(
      scheme: "https",
      port: 443,
      queryParameters: {
        "aid": '6383',
        "app_name": "douyin_web",
        "live_id": '1',
        "device_platform": "web",
        "language": "zh-CN",
        "enter_from": "link_share",
        "cookie_enabled": "true",
        "screen_width": "1980",
        "screen_height": "1080",
        "browser_language": "zh-CN",
        "browser_platform": "Win32",
        "browser_name": kBrowserName,
        "browser_version": kBrowserVersion,
        "browser_online": "true",
        "count": '15',
        "offset": ((page - 1) * 15).toString(),
        "partition": partitionId,
        "partition_type": partitionType,
        "req_from": '2',
      },
    );
    var requestUrl = DouyinSign.getAbogusUrl(uri.toString(), kDefaultUserAgent);

    var result = await HttpClient.instance.getJson(
      requestUrl,
      header: await getRequestHeaders(),
    );

    final roomData = _resolveCategoryRoomData(result);
    var hasMore = roomData.length >= 15;
    var items = <LiveRoomItem>[];
    for (var item in roomData) {
      var roomItem = LiveRoomItem(
        roomId: item["web_rid"],
        title: item["room"]["title"].toString(),
        cover: item["room"]["cover"]["url_list"][0].toString(),
        userName: item["room"]["owner"]["nickname"].toString(),
        online:
            int.tryParse(
              item["room"]["room_view_stats"]["display_value"].toString(),
            ) ??
            0,
      );
      items.add(roomItem);
    }
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  @override
  Future<LiveCategoryResult> getRecommendRooms({int page = 1}) async {
    // 对应网页版「更多直播 - 全部」向下滚动时的请求。
    //
    // 接口参数（2026-11-30 实测）：
    // - enter_source/source_key 必须用 web_homepage_hot_web_live_card：
    //   换成 web_homepage_hot_web_live_cell 时接口一批只返回 6 个直播间
    //   （表现就是「首屏只有 6 个，加载更多只多 1~3 个」）
    // - custom_count 实际生效上限是 20，网页端用的也是 20
    // - 用响应里的 extra.max_time 作为下一次滚动加载的游标，可显著减少重复
    // - 推荐池本身仍有重叠，需要按房间号去重（网页端同样去重）
    // 分类浏览仍由 getCategores()/getCategoryRooms() 提供，不依赖这里的接口。
    // 第一页代表一次全新的推荐流，重置游标与去重记录。
    if (page == 1) {
      _recommendMaxTime = 0;
      _recommendRoomIds.clear();
    }
    var items = <LiveRoomItem>[];
    var hasMore = true;
    // 推荐池每批约 20 个，且与已加载内容有 30%~50% 重叠（实测）。
    // 一页目标 20 个：不够时用新的 max_time 再要一批，最多请求两次，
    // 避免「加载更多只多 1~3 个」以及整批重复导致列表直接判定没有更多。
    const targetCount = 20;
    for (var attempt = 0; attempt < 2; attempt++) {
      var cursor = _recommendMaxTime > 0
          ? _recommendMaxTime
          : DateTime.now().millisecondsSinceEpoch;
      var uri = Uri.parse("https://live.douyin.com/webcast/feed/").replace(
        scheme: "https",
        port: 443,
        queryParameters: {
          "aid": '6383',
          "device_platform": "web",
          "channel": "channel_pc_web",
          "request_tag_from": "web",
          "need_map": '1',
          "app_name": "douyin_web",
          "live_id": '1',
          "language": "zh-CN",
          "is_draw": '1',
          "inner_from_drawer": '0',
          "custom_count": '20',
          "action": "load_more",
          "action_type": "loadmore",
          "enter_source": "web_homepage_hot_web_live_card",
          "source_key": "web_homepage_hot_web_live_card",
          "max_time": cursor.toString(),
        },
      );
      var requestUrl = DouyinSign.getAbogusUrl(
        uri.toString(),
        kDefaultUserAgent,
      );

      var result = await HttpClient.instance.getJson(
        requestUrl,
        header: await getRequestHeaders(),
      );

      var feedData = result is Map ? result["data"] : null;
      if (feedData is! List) {
        // 已经拿到过数据就不要再把整页作废
        if (items.isNotEmpty) {
          break;
        }
        throw CoreError("抖音推荐流接口返回异常");
      }
      // 用响应返回的 max_time 推进游标，下一次滚动加载才会拿到新的直播间。
      var extra = result is Map ? result["extra"] : null;
      var nextMaxTime = extra is Map
          ? int.tryParse(extra["max_time"]?.toString() ?? "")
          : null;
      if (nextMaxTime != null && nextMaxTime > 0) {
        _recommendMaxTime = nextMaxTime;
      }
      hasMore = extra is Map && extra["has_more"] == true;
      _appendRecommendRooms(feedData, items);
      if (items.length >= targetCount || !hasMore) {
        break;
      }
      _logDebug(
        "推荐流去重后只有 ${items.length} 个，用新的 max_time 再拉一批"
        "（第${attempt + 2}次）",
      );
    }
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  /// 解析推荐流条目并做批内 / 跨页去重
  void _appendRecommendRooms(List feedData, List<LiveRoomItem> items) {
    var seenInPage = <String>{};
    for (var entry in feedData) {
      var room = entry is Map ? entry["data"] : null;
      if (room is! Map) {
        continue;
      }
      var owner = room["owner"];
      if (owner is! Map) {
        continue;
      }
      // feed 条目外层的 rid 是推荐流自身的 id，房间号在 owner.web_rid。
      var roomId = owner["web_rid"]?.toString() ?? "";
      if (roomId.isEmpty ||
          roomId == "0" ||
          roomId == "null" ||
          !seenInPage.add(roomId) ||
          !_recommendRoomIds.add(roomId)) {
        continue;
      }
      var coverUrls = room["cover"]?["url_list"];
      items.add(
        LiveRoomItem(
          roomId: roomId,
          title: room["title"].toString(),
          cover: coverUrls is List && coverUrls.isNotEmpty
              ? coverUrls.first.toString()
              : "",
          userName: owner["nickname"].toString(),
          online:
              int.tryParse(
                room["room_view_stats"]?["display_value"]?.toString() ?? "",
              ) ??
              0,
        ),
      );
    }
  }

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async {
    // 有两种roomId，一种是webRid，一种是roomId
    // roomId是一次性的，用户每次重新开播都会生成一个新的roomId
    // roomId一般长度为19位，例如：7376429659866598196
    // webRid是固定的，用户每次开播都是同一个webRid
    // webRid一般长度为11-12位，例如：416144012050
    // 这里简单进行判断，如果roomId长度小于15，则认为是webRid
    if (roomId.length <= 16) {
      var webRid = roomId;
      return await getRoomDetailByWebRid(webRid);
    }

    return await getRoomDetailByRoomId(roomId);
  }

  /// 通过roomId获取直播间信息
  /// - [roomId] 直播间ID
  /// - 返回直播间信息
  Future<LiveRoomDetail> getRoomDetailByRoomId(String roomId) async {
    // 读取房间信息
    var roomData = await _getRoomDataByRoomId(roomId);

    // 通过房间信息获取WebRid
    var webRid = roomData["data"]["room"]["owner"]["web_rid"].toString();

    // 读取用户唯一ID，用于弹幕连接
    // 似乎这个参数不是必须的，先随机生成一个
    //var userUniqueId = await _getUserUniqueId(webRid);
    var userUniqueId = generateRandomNumber(12).toString();

    var room = roomData["data"]["room"];
    var owner = room["owner"];

    var status = asT<int?>(room["status"]) ?? 0;

    // roomId是一次性的，用户每次重新开播都会生成一个新的roomId
    // 所以如果roomId对应的直播间状态不是直播中，就通过webRid获取直播间信息
    if (status == 4) {
      var result = await getRoomDetailByWebRid(webRid);
      return result;
    }

    var roomStatus = status == 2;
    // 主要是为了获取cookie,用于弹幕websocket连接
    var headers = await getRequestHeaders();

    return LiveRoomDetail(
      roomId: webRid,
      title: room["title"].toString(),
      cover: roomStatus ? room["cover"]["url_list"][0].toString() : "",
      userName: owner["nickname"].toString(),
      userAvatar: owner["avatar_thumb"]["url_list"][0].toString(),
      online: roomStatus
          ? asT<int?>(room["room_view_stats"]["display_value"]) ?? 0
          : 0,
      status: roomStatus,
      url: "https://live.douyin.com/$webRid",
      introduction: owner["signature"].toString(),
      notice: "",
      danmakuData: DouyinDanmakuArgs(
        webRid: webRid,
        roomId: roomId,
        userId: userUniqueId,
        cookie: headers["cookie"],
      ),
      data: _withVoiceRoomFlag(
        room["stream_url"],
        isVoiceRoom: _isVoiceRoom(room),
      ),
    );
  }

  /// 通过WebRid获取直播间信息
  /// - [webRid] 直播间RID
  /// - 返回直播间信息
  Future<LiveRoomDetail> getRoomDetailByWebRid(String webRid) async {
    Object? apiError;
    try {
      var result = await _getRoomDetailByWebRidApi(webRid);
      return result;
    } catch (e) {
      apiError = e;
      CoreLog.error(e);
    }
    try {
      return await _getRoomDetailByWebRidHtml(webRid);
    } catch (e) {
      CoreLog.error(e);
      // 两条路径都失败时把两次的失败原因一起抛出：
      // 直接抛最后一个异常经常是 FormatException / Exception，
      // 上层只看到一个没有信息量的对象（界面上就是「错误信息：null」）。
      throw CoreError(
        "抖音直播间 $webRid 信息获取失败\n"
        "接口：$apiError\n"
        "网页：$e",
      );
    }
  }

  /// 抖音语音直播 / 语音连线（电台）房：拉流里没有真实视频。
  /// - 纯语音直播（live_type_audio）：视频轨是纯黑占位；
  /// - 语音连线房：视频轨是 256x256 纯色占位，连麦画面由客户端 RTC 单独合成。
  bool _isVoiceRoom(Map room) {
    final audioLive =
        room["live_type_audio"] == true ||
        asT<int?>(room["live_type_audio"]) == 1;
    if (audioLive) {
      return true;
    }
    final mode = asT<int?>(room["live_room_mode"]) ?? 0;
    final linker = room["linker_detail"];
    final functionType = linker is Map
        ? linker["function_type"]?.toString() ?? ""
        : "";
    final streamData = room["stream_url"] is Map
        ? room["stream_url"] as Map
        : const {};
    final core = streamData["live_core_sdk_data"] is Map
        ? streamData["live_core_sdk_data"] as Map
        : const {};
    final pullData = core["pull_data"] is Map
        ? core["pull_data"] as Map
        : const {};
    final options = pullData["options"] is Map
        ? pullData["options"] as Map
        : const {};
    final def = options["default_quality"] is Map
        ? options["default_quality"] as Map
        : const {};
    final resolution = def["resolution"]?.toString() ?? "";
    final extra = streamData["extra"] is Map
        ? streamData["extra"] as Map
        : const {};
    final width = asT<int?>(extra["width"]) ?? 0;
    final height = asT<int?>(extra["height"]) ?? 0;
    final tinyVideo =
        resolution == "256x256" ||
        (width > 0 && width <= 256 && height > 0 && height <= 256);
    return (mode == 3 || functionType == "radio") && tinyVideo;
  }

  /// 给 stream_url 打标记，供播放层识别语音连线房并展示占位画面。
  Map<String, dynamic> _withVoiceRoomFlag(
    dynamic streamUrl, {
    required bool isVoiceRoom,
  }) {
    final data = streamUrl is Map
        ? Map<String, dynamic>.from(streamUrl)
        : <String, dynamic>{};
    if (isVoiceRoom) {
      data["isVoiceRoom"] = true;
    }
    return data;
  }

  /// 通过主播 sec_uid 从用户主页接口拿到当前直播间的一次性 room_id。
  ///
  /// 电脑端「该直播类型暂未支持」的房间在 web/enter 接口里 data.data 为空，
  /// 但用户主页接口仍会返回 room_id，可再走移动端 reflow 接口取流。
  Future<String> _getRoomIdBySecUid(String? secUid) async {
    if (secUid == null || secUid.isEmpty) {
      return "";
    }
    try {
      final headers = await getRequestHeaders();
      headers.remove("Authority");
      headers["Referer"] = "https://www.douyin.com/user/$secUid";
      final result = await HttpClient.instance.getJson(
        "https://www.douyin.com/aweme/v1/web/user/profile/other/",
        queryParameters: {
          "device_platform": "webapp",
          "aid": "6383",
          "channel": "channel_pc_web",
          "sec_user_id": secUid,
          "version_code": "170400",
          "version_name": "17.4.0",
          "cookie_enabled": "true",
          "screen_width": "1980",
          "screen_height": "1080",
          "browser_language": "zh-CN",
          "browser_platform": "Win32",
          "browser_name": kBrowserName,
          "browser_version": kBrowserVersion,
          "browser_online": "true",
        },
        header: headers,
      );
      if (result is! Map || result["user"] is! Map) {
        return "";
      }
      final user = result["user"] as Map;
      final roomId =
          user["room_id"]?.toString() ?? user["room_id_str"]?.toString() ?? "";
      if (roomId.isEmpty || roomId == "0") {
        return "";
      }
      return roomId;
    } catch (e) {
      CoreLog.error(e);
      return "";
    }
  }

  /// 尝试用移动端 reflow 接口补齐电脑端不支持的直播间。
  /// 只在移动端返回 status=2（直播中）时生效，否则返回 null 让调用方回退未开播详情。
  Future<LiveRoomDetail?> _tryGetLiveDetailByMobile(
    String webRid,
    String? secUid,
  ) async {
    final roomId = await _getRoomIdBySecUid(secUid);
    if (roomId.isEmpty) {
      return null;
    }
    try {
      final roomData = await _getRoomDataByRoomId(roomId);
      final rawRoom = roomData["data"] is Map ? roomData["data"]["room"] : null;
      if (rawRoom is! Map || (asT<int?>(rawRoom["status"]) ?? 0) != 2) {
        return null;
      }
      final owner = rawRoom["owner"] is Map
          ? rawRoom["owner"] as Map
          : const {};
      final actualWebRid = owner["web_rid"]?.toString() ?? webRid;
      final headers = await getRequestHeaders();
      _logDebug("抖音直播间 $webRid 通过移动端接口获取到流（roomId=$roomId）");
      return LiveRoomDetail(
        roomId: actualWebRid,
        title: rawRoom["title"]?.toString() ?? "",
        cover: firstUrlFrom(rawRoom["cover"]),
        userName: owner["nickname"]?.toString() ?? "",
        userAvatar: firstUrlFrom(owner["avatar_thumb"]),
        online: asT<int?>(rawRoom["room_view_stats"]?["display_value"]) ?? 0,
        status: true,
        url: "https://live.douyin.com/$actualWebRid",
        introduction: owner["signature"]?.toString() ?? "",
        notice: "",
        danmakuData: DouyinDanmakuArgs(
          webRid: actualWebRid,
          roomId: roomId,
          userId: generateRandomNumber(12).toString(),
          cookie: headers["cookie"] ?? "",
        ),
        data: _withVoiceRoomFlag(
          rawRoom["stream_url"] ?? const {},
          isVoiceRoom: _isVoiceRoom(rawRoom),
        ),
      );
    } catch (e) {
      CoreLog.error(e);
      return null;
    }
  }

  /// 通过WebRid访问直播间API，从API中获取直播间信息
  /// - [webRid] 直播间RID
  /// - 返回直播间信息
  Future<LiveRoomDetail> _getRoomDetailByWebRidApi(String webRid) async {
    // 读取房间信息
    var data = await _getRoomDataByApi(webRid);
    final rooms = data["data"] is List ? data["data"] as List : const [];
    final userData = data["user"] is Map ? data["user"] as Map : const {};

    // 读取用户唯一ID，用于弹幕连接
    // 似乎这个参数不是必须的，先随机生成一个
    //var userUniqueId = await _getUserUniqueId(webRid);
    var userUniqueId = generateRandomNumber(12).toString();

    // 主要是为了获取cookie,用于弹幕websocket连接
    var headers = await getRequestHeaders();

    // 未开播时接口只返回主播信息，data.data 是空数组，房间条目根本不存在。
    // 这时要返回「未开播」的详情，而不是让 [0] 抛 RangeError。
    if (rooms.isEmpty) {
      // 电脑端不支持的直播类型（如语音/玩法直播）也会走到这里：
      // 先尝试移动端 reflow 接口，能取到正在直播的流就按直播处理。
      final mobileDetail = await _tryGetLiveDetailByMobile(
        webRid,
        userData["sec_uid"]?.toString(),
      );
      if (mobileDetail != null) {
        return mobileDetail;
      }
      _logDebug("抖音直播间 $webRid 未开播，接口未返回房间条目");
      return LiveRoomDetail(
        roomId: webRid,
        title: "",
        cover: "",
        userName: userData["nickname"]?.toString() ?? "",
        userAvatar: firstUrlFrom(userData["avatar_thumb"]),
        online: 0,
        status: false,
        url: "https://live.douyin.com/$webRid",
        introduction: userData["signature"]?.toString() ?? "",
        notice: "",
        danmakuData: DouyinDanmakuArgs(
          webRid: webRid,
          roomId: userData["id_str"]?.toString() ?? webRid,
          userId: userUniqueId,
          cookie: headers["cookie"] ?? "",
        ),
        data: const {},
      );
    }

    var roomData = rooms.first is Map ? rooms.first as Map : const {};
    var roomId = roomData["id_str"]?.toString() ?? webRid;
    var owner = roomData["owner"] is Map ? roomData["owner"] as Map : const {};
    var roomStatus = (asT<int?>(roomData["status"]) ?? 0) == 2;

    return LiveRoomDetail(
      roomId: webRid,
      title: roomData["title"]?.toString() ?? "",
      cover: roomStatus ? firstUrlFrom(roomData["cover"]) : "",
      userName: roomStatus
          ? owner["nickname"]?.toString() ?? ""
          : userData["nickname"]?.toString() ?? "",
      userAvatar: roomStatus
          ? firstUrlFrom(owner["avatar_thumb"])
          : firstUrlFrom(userData["avatar_thumb"]),
      online: roomStatus
          ? asT<int?>(roomData["room_view_stats"]?["display_value"]) ?? 0
          : 0,
      status: roomStatus,
      url: "https://live.douyin.com/$webRid",
      introduction: owner["signature"]?.toString() ?? "",
      notice: "",
      danmakuData: DouyinDanmakuArgs(
        webRid: webRid,
        roomId: roomId,
        userId: userUniqueId,
        cookie: headers["cookie"] ?? "",
      ),
      data: roomStatus
          ? _withVoiceRoomFlag(
              roomData["stream_url"] ?? const {},
              isVoiceRoom: _isVoiceRoom(roomData),
            )
          : const {},
    );
  }

  /// 通过WebRid访问直播间网页，从网页HTML中获取直播间信息
  /// - [webRid] 直播间RID
  /// - 返回直播间信息
  Future<LiveRoomDetail> _getRoomDetailByWebRidHtml(String webRid) async {
    var roomData = await _getRoomDataByHtml(webRid);
    final roomStore = roomData["roomStore"] is Map
        ? roomData["roomStore"] as Map
        : const {};
    final roomInfo = roomStore["roomInfo"] is Map
        ? roomStore["roomInfo"] as Map
        : const {};
    final odin = roomData["userStore"] is Map
        ? (roomData["userStore"] as Map)["odin"]
        : null;

    // 未开播时 roomInfo 里没有 room 字段，只有 anchor / roomId / web_rid。
    final room = roomInfo["room"] is Map ? roomInfo["room"] as Map : null;
    final anchor = roomInfo["anchor"] is Map
        ? roomInfo["anchor"] as Map
        : const {};
    final owner = room != null && room["owner"] is Map
        ? room["owner"] as Map
        : const {};

    // 网页端提示「电脑端暂未支持」时同样没有 room 字段，
    // 用主播 sec_uid 走移动端 reflow 接口兜底。
    if (room == null) {
      final mobileDetail = await _tryGetLiveDetailByMobile(
        webRid,
        anchor["sec_uid"]?.toString(),
      );
      if (mobileDetail != null) {
        return mobileDetail;
      }
    }

    final roomStatus = room != null && (asT<int?>(room["status"]) ?? 0) == 2;

    var roomId =
        room?["id_str"]?.toString() ?? anchor["id_str"]?.toString() ?? webRid;
    var userUniqueId = odin is Map
        ? odin["user_unique_id"]?.toString() ??
              generateRandomNumber(12).toString()
        : generateRandomNumber(12).toString();

    // 主要是为了获取cookie,用于弹幕websocket连接
    var headers = await getRequestHeaders();

    return LiveRoomDetail(
      roomId: webRid,
      title: room?["title"]?.toString() ?? "",
      cover: roomStatus ? firstUrlFrom(room["cover"]) : "",
      userName: roomStatus
          ? owner["nickname"]?.toString() ?? ""
          : anchor["nickname"]?.toString() ?? "",
      userAvatar: roomStatus
          ? firstUrlFrom(owner["avatar_thumb"])
          : firstUrlFrom(anchor["avatar_thumb"]),
      online: roomStatus
          ? asT<int?>(room["room_view_stats"]?["display_value"]) ?? 0
          : 0,
      status: roomStatus,
      url: "https://live.douyin.com/$webRid",
      introduction: owner["signature"]?.toString() ?? "",
      notice: "",
      danmakuData: DouyinDanmakuArgs(
        webRid: webRid,
        roomId: roomId,
        userId: userUniqueId,
        cookie: headers["cookie"] ?? "",
      ),
      data: roomStatus
          ? _withVoiceRoomFlag(
              room["stream_url"] ?? const {},
              isVoiceRoom: _isVoiceRoom(room),
            )
          : const {},
    );
  }

  /// 读取用户的唯一ID
  /// - [webRid] 直播间RID
  // ignore: unused_element
  Future<String> _getUserUniqueId(String webRid) async {
    try {
      var webInfo = await _getRoomDataByHtml(webRid);
      return webInfo["userStore"]["odin"]["user_unique_id"].toString();
    } catch (e) {
      return generateRandomNumber(12).toString();
    }
  }

  /// 进入直播间前需要先获取cookie
  /// - [webRid] 直播间RID
  Future<String> _getWebCookie(String webRid) async {
    var headers = await getRequestHeaders();
    var headResp = await HttpClient.instance.head(
      "https://live.douyin.com/$webRid",
      header: headers,
    );
    var dyCookie = "";
    headResp.headers["set-cookie"]?.forEach((element) {
      var cookie = element.split(";")[0];
      if (cookie.contains("ttwid")) {
        dyCookie += "$cookie;";
      }
      if (cookie.contains("__ac_nonce")) {
        dyCookie += "$cookie;";
      }
      if (cookie.contains("msToken")) {
        dyCookie += "$cookie;";
      }
    });
    if (dyCookie.trim().isEmpty) {
      // 本会话已经注册过 ttwid 时 HEAD 不会再次下发 cookie，
      // 这里必须沿用会话 ttwid，否则房间页会被当成未授权访问，
      // 返回的页面里没有 roomStore 数据，解析直接失败。
      dyCookie = headers["cookie"] ?? "";
    }
    return dyCookie;
  }

  /// 通过webRid获取直播间Web信息
  /// - [webRid] 直播间RID
  Future<Map> _getRoomDataByHtml(String webRid) async {
    var dyCookie = await _getWebCookie(webRid);
    var result = await HttpClient.instance.getText(
      "https://live.douyin.com/$webRid",
      queryParameters: {},
      header: {
        "Authority": kDefaultAuthority,
        "Referer": kDefaultReferer,
        "Cookie": dyCookie,
        "User-Agent": kDefaultUserAgent,
      },
    );

    var renderData =
        RegExp(
          r'\{\\"state\\":\{\\"appStore.*?\]\\n',
        ).firstMatch(result)?.group(0) ??
        "";
    if (renderData.trim().isEmpty) {
      // 页面没有 roomStore 数据：通常是风控页 / 验证页，或者直播间已被删除。
      // 这里直接给出可读原因，避免后面 json.decode("") 抛 FormatException。
      throw CoreError("抖音直播间页面解析失败，可能触发风控或直播间不存在");
    }
    var str = renderData
        .trim()
        .replaceAll('\\"', '"')
        .replaceAll(r"\\", r"\")
        .replaceAll(']\\n', "");
    var renderDataJson = json.decode(str);
    return renderDataJson["state"];
  }

  /// 通过webRid获取直播间Web信息
  /// - [webRid] 直播间RID
  Future<Map> _getRoomDataByApi(String webRid) async {
    String serverUrl = "https://live.douyin.com/webcast/room/web/enter/";

    // 提前获取 headers
    var requestHeader = await getRequestHeaders();

    // 使用动态 Referer（包含房间号，参考 DouyinLiveRecorder）
    requestHeader["Referer"] = "https://live.douyin.com/$webRid";

    var uri = Uri.parse(serverUrl).replace(
      scheme: "https",
      port: 443,
      queryParameters: {
        "aid": '6383',
        "app_name": "douyin_web",
        "live_id": '1',
        "device_platform": "web",
        "language": "zh-CN",
        "browser_language": "zh-CN",
        "browser_platform": "Win32",
        "browser_name": kBrowserName,
        "browser_version": kBrowserVersion,
        "web_rid": webRid,
        "msToken": "",
      },
    );
    var requestUrl = DouyinSign.getAbogusUrl(uri.toString(), kDefaultUserAgent);

    var result = await HttpClient.instance.getJson(
      requestUrl,
      header: requestHeader,
    );

    // 2026-12 实测：enter 接口带上 a_bogus 后可能返回 200 + 空 body
    // （Dio 解析结果为 null），而无签名请求正常返回房间数据。
    // 这里先信任带签名的结果，异常时无签名重试一次，再由上层决定是否回退网页解析。
    if (!_isValidEnterResult(result)) {
      _logDebug("抖音 enter 接口带签名返回空数据，尝试无签名重试");
      result = await HttpClient.instance.getJson(
        uri.toString(),
        header: requestHeader,
      );
    }

    if (!_isValidEnterResult(result)) {
      throw CoreError("抖音直播间接口返回空数据，可能已触发访问限制");
    }

    return result["data"];
  }

  bool _isValidEnterResult(dynamic result) {
    if (result is! Map) {
      return false;
    }
    final data = result["data"];
    if (data is! Map || data["data"] is! List) {
      return false;
    }
    return true;
  }

  /// 通过roomId获取直播间信息
  /// - [roomId] 直播间ID
  Future<Map> _getRoomDataByRoomId(String roomId) async {
    var result = await HttpClient.instance.getJson(
      'https://webcast.amemv.com/webcast/room/reflow/info/',
      queryParameters: {
        "type_id": 0,
        "live_id": 1,
        "room_id": roomId,
        "sec_user_id": "",
        "version_code": "99.99.99",
        "app_id": 6383,
      },
      header: await getRequestHeaders(),
    );
    return result;
  }

  /// sdk_key 对应的 flv/hls 地址键，优先按名字匹配，匹配不到再按清晰度等级排位。
  List<String> _qualityKeysForSdk(String? sdkKey) {
    switch (sdkKey) {
      case 'origin':
        return const ['FULL_HD1', 'ORIGIN', 'UHD'];
      case 'uhd':
        return const ['UHD', 'FULL_HD1'];
      case 'hd':
        return const ['HD1', 'HD'];
      case 'sd':
        return const ['SD1', 'SD'];
      case 'ld':
        return const ['LD1', 'LD'];
      case 'ao':
        return const ['AO1', 'AO'];
      default:
        return const [];
    }
  }

  String? _urlForKeys(Map entries, List<String> keys) {
    for (final key in keys) {
      for (final entry in entries.entries) {
        if (entry.key.toString().toUpperCase() == key) {
          final value = entry.value;
          if (value is String && value.isNotEmpty) {
            return value;
          }
        }
      }
    }
    return null;
  }

  String? _urlAtIndex(Map entries, int index) {
    if (entries.isEmpty) {
      return null;
    }
    final bounded = index.clamp(0, entries.length - 1).toInt();
    final value = entries.values.elementAt(bounded);
    return value is String && value.isNotEmpty ? value : null;
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) async {
    List<LivePlayQuality> qualities = [];

    try {
      final streamInfo = detail.data is Map ? detail.data as Map : const {};
      var liveCoreData = streamInfo["live_core_sdk_data"];

      if (liveCoreData == null) {
        return qualities;
      }

      var pullData = liveCoreData["pull_data"];

      if (pullData == null) {
        return qualities;
      }

      var options = pullData["options"];
      var qualityList = options?["qualities"];
      var streamData = pullData["stream_data"]?.toString() ?? "";

      if (streamData.startsWith('{')) {
        var qualityData = json.decode(streamData)["data"] as Map;
        final rawQualities = qualityList is List ? qualityList : <dynamic>[];

        for (var quality in rawQualities) {
          if (quality is! Map) {
            continue;
          }
          List<String> urls = [];
          final sdkKey = quality["sdk_key"]?.toString();
          final streamUrls = sdkKey == null ? null : qualityData[sdkKey];

          if (streamUrls is Map) {
            final main = streamUrls["main"];
            if (main is Map) {
              final flvUrl = main["flv"]?.toString();
              final hlsUrl = main["hls"]?.toString();
              if (flvUrl != null && flvUrl.isNotEmpty) {
                urls.add(flvUrl);
              }
              if (hlsUrl != null && hlsUrl.isNotEmpty) {
                urls.add(hlsUrl);
              }
            }
          }

          if (urls.isNotEmpty) {
            qualities.add(
              LivePlayQuality(
                quality: quality["name"]?.toString() ?? sdkKey ?? "默认",
                sort: asT<int?>(quality["level"]) ?? 0,
                data: urls,
              ),
            );
          }
        }

        // 极端情况下 options 没有 qualities，直接从 stream_data 里列地址。
        if (qualities.isEmpty && qualityData["data"] is Map) {
          final data = qualityData["data"] as Map;
          var sort = data.length;
          for (final key in data.keys) {
            final main = data[key]?["main"];
            if (main is! Map) {
              continue;
            }
            List<String> urls = [];
            final flvUrl = main["flv"]?.toString();
            final hlsUrl = main["hls"]?.toString();
            if (flvUrl != null && flvUrl.isNotEmpty) {
              urls.add(flvUrl);
            }
            if (hlsUrl != null && hlsUrl.isNotEmpty) {
              urls.add(hlsUrl);
            }
            if (urls.isNotEmpty) {
              qualities.add(
                LivePlayQuality(
                  quality: key.toString(),
                  sort: sort--,
                  data: urls,
                ),
              );
            }
          }
        }
      } else {
        // 网页 SSR 数据里 stream_data 只是 "$13" 占位符，
        // 需要改用 flv_pull_url / hls_pull_url_map 生成地址。
        final flvEntries = streamInfo["flv_pull_url"] is Map
            ? streamInfo["flv_pull_url"] as Map
            : const {};
        final hlsEntries = streamInfo["hls_pull_url_map"] is Map
            ? streamInfo["hls_pull_url_map"] as Map
            : const {};
        final rawQualities = qualityList is List ? qualityList : <dynamic>[];

        if (rawQualities.isEmpty) {
          final keys = <String>[...flvEntries.keys.map((e) => e.toString())];
          for (final key in hlsEntries.keys) {
            if (!keys.contains(key.toString())) {
              keys.add(key.toString());
            }
          }
          for (var i = 0; i < keys.length; i++) {
            final key = keys[i];
            List<String> urls = [];
            final flvUrl = _urlForKeys(flvEntries, [key]);
            final hlsUrl = _urlForKeys(hlsEntries, [key]);
            if (flvUrl != null) urls.add(flvUrl);
            if (hlsUrl != null) urls.add(hlsUrl);
            if (urls.isNotEmpty) {
              qualities.add(
                LivePlayQuality(
                  quality: key,
                  sort: keys.length - i,
                  data: urls,
                ),
              );
            }
          }
        } else {
          // 等级只用来排序/兜底：该房间只有一条 FULL_HD1 而 quality.level=3，
          // 旧逻辑算出 1-3=-2 导致没有任何可用地址。
          final levels =
              rawQualities
                  .whereType<Map>()
                  .map((q) => asT<int?>(q["level"]) ?? 0)
                  .toSet()
                  .toList()
                ..sort();

          for (var quality in rawQualities) {
            if (quality is! Map) {
              continue;
            }
            final sdkKey = quality["sdk_key"]?.toString();
            final level = asT<int?>(quality["level"]) ?? 0;
            final rank = levels.indexOf(level);
            final flvIndex = flvEntries.length - 1 - rank;
            final hlsIndex = hlsEntries.length - 1 - rank;
            final matchedKeys = _qualityKeysForSdk(sdkKey);

            List<String> urls = [];
            final flvUrl =
                _urlForKeys(flvEntries, matchedKeys) ??
                _urlAtIndex(flvEntries, flvIndex);
            final hlsUrl =
                _urlForKeys(hlsEntries, matchedKeys) ??
                _urlAtIndex(hlsEntries, hlsIndex);
            if (flvUrl != null) urls.add(flvUrl);
            if (hlsUrl != null) urls.add(hlsUrl);

            if (urls.isNotEmpty) {
              qualities.add(
                LivePlayQuality(
                  quality: quality["name"]?.toString() ?? sdkKey ?? "默认",
                  sort: level,
                  data: urls,
                ),
              );
            }
          }
        }
      }
    } catch (e, stackTrace) {
      CoreLog.error(e);
      CoreLog.error(stackTrace);
    }

    qualities.sort((a, b) => b.sort.compareTo(a.sort));
    _logDebug("获取到的画质列表: ${qualities.map((q) => q.quality).toList()}");
    return qualities;
  }

  @override
  Future<LivePlayUrl> getPlayUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) async {
    // 返回列表的副本，防止外部 clear() 影响原始数据
    return LivePlayUrl(urls: List<String>.from(quality.data));
  }

  @override
  Future<LiveSearchRoomResult> searchRooms(
    String keyword, {
    int page = 1,
  }) async {
    String serverUrl = "https://www.douyin.com/aweme/v1/web/live/search/";
    var uri = Uri.parse(serverUrl).replace(
      scheme: "https",
      port: 443,
      queryParameters: {
        "device_platform": "webapp",
        "aid": "6383",
        "channel": "channel_pc_web",
        "search_channel": "aweme_live",
        "keyword": keyword,
        "search_source": "switch_tab",
        "query_correct_type": "1",
        "is_filter_search": "0",
        "from_group_id": "",
        "offset": ((page - 1) * 10).toString(),
        "count": "10",
        "pc_client_type": "1",
        "version_code": "170400",
        "version_name": "17.4.0",
        "cookie_enabled": "true",
        "screen_width": "1980",
        "screen_height": "1080",
        "browser_language": "zh-CN",
        "browser_platform": "Win32",
        "browser_name": kBrowserName,
        "browser_version": kBrowserVersion,
        "browser_online": "true",
        "engine_name": "Blink",
        "engine_version": kBrowserVersion,
        "os_name": "Windows",
        "os_version": "10",
        "cpu_core_num": "12",
        "device_memory": "8",
        "platform": "PC",
        "downlink": "10",
        "effective_type": "4g",
        "round_trip_time": "100",
        "webid": "7382872326016435738",
      },
    );
    //var requlestUrl = await getAbogusUrl(uri.toString());
    var requlestUrl = uri.toString();
    var headResp = await HttpClient.instance.head(
      'https://live.douyin.com',
      header: await getRequestHeaders(includeFullCookie: true),
    );
    var dyCookie = "";
    headResp.headers["set-cookie"]?.forEach((element) {
      var cookie = element.split(";")[0];
      if (cookie.contains("ttwid")) {
        dyCookie += "$cookie;";
      }
      if (cookie.contains("__ac_nonce")) {
        dyCookie += "$cookie;";
      }
    });

    var result = await HttpClient.instance.getJson(
      requlestUrl,
      queryParameters: {},
      header: {
        "Authority": 'www.douyin.com',
        'accept': 'application/json, text/plain, */*',
        'accept-language': 'zh-CN,zh;q=0.9,en;q=0.8',
        'cookie': dyCookie,
        'priority': 'u=1, i',
        'referer':
            'https://www.douyin.com/search/${Uri.encodeComponent(keyword)}?type=live',
        'sec-ch-ua':
            '"Microsoft Edge";v="125", "Chromium";v="125", "Not.A/Brand";v="24"',
        'sec-ch-ua-mobile': '?0',
        'sec-ch-ua-platform': '"Windows"',
        'sec-fetch-dest': 'empty',
        'sec-fetch-mode': 'cors',
        'sec-fetch-site': 'same-origin',
        'user-agent': kDefaultUserAgent,
      },
    );
    if (result == "" || result == 'blocked') {
      throw Exception("抖音搜索被限制，请稍后再试");
    }
    var items = <LiveRoomItem>[];
    for (var item in result["data"] ?? []) {
      var itemData = json.decode(item["lives"]["rawdata"].toString());
      var roomItem = LiveRoomItem(
        roomId: itemData["owner"]["web_rid"].toString(),
        title: itemData["title"].toString(),
        cover: itemData["cover"]["url_list"][0].toString(),
        userName: itemData["owner"]["nickname"].toString(),
        online: int.tryParse(itemData["stats"]["total_user"].toString()) ?? 0,
      );
      items.add(roomItem);
    }
    return LiveSearchRoomResult(hasMore: items.length >= 10, items: items);
  }

  @override
  Future<LiveSearchAnchorResult> searchAnchors(
    String keyword, {
    int page = 1,
  }) async {
    throw Exception("抖音暂不支持搜索主播，请直接搜索直播间");
  }

  @override
  Future<bool> getLiveStatus({required String roomId}) async {
    var result = await getRoomDetail(roomId: roomId);
    return result.status;
  }

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({
    required String roomId,
  }) {
    return Future.value(<LiveSuperChatMessage>[]);
  }

  //生成指定长度的16进制随机字符串
  String generateRandomString(int length) {
    var random = Random.secure();
    var values = List<int>.generate(length, (i) => random.nextInt(16));
    StringBuffer stringBuffer = StringBuffer();
    for (var item in values) {
      stringBuffer.write(item.toRadixString(16));
    }
    return stringBuffer.toString();
  }

  // 生成随机的数字
  int generateRandomNumber(int length) {
    var random = Random.secure();
    var values = List<int>.generate(length, (i) => random.nextInt(10));
    StringBuffer stringBuffer = StringBuffer();
    for (var item in values) {
      stringBuffer.write(item);
    }
    return int.tryParse(stringBuffer.toString()) ??
        Random().nextInt(1000000000);
  }
}
