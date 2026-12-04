package top.p2premote.android;

import android.app.Activity;
import android.Manifest;
import android.content.pm.PackageManager;
import android.os.Build;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.net.VpnService;
import android.os.Bundle;
import androidx.core.content.ContextCompat;
import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.EventChannel;
import org.json.JSONArray;
import org.json.JSONObject;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class MainActivity extends FlutterActivity {
    private static final int VPN_REQUEST = 410;
    private static final int NOTIFICATION_REQUEST = 411;
    private MethodChannel.Result notificationResult;
    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private SessionStore store;
    private ApiClient api;
    private volatile JSONObject tunnel = new JSONObject();
    private volatile JSONObject speedTest = new JSONObject();
    private Intent pendingTunnel;
    private MethodChannel.Result pendingResult;
    private EventChannel.EventSink events;
    private final BroadcastReceiver receiver = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            JSONObject snapshot = new JSONObject();
            try {
                Bundle extras = intent.getExtras();
                if (extras != null) {
                    for (String key : extras.keySet()) snapshot.put(key, extras.get(key));
                }
                String kind;
                if (WgvpnService.ACTION_SPEED_RESULT.equals(intent.getAction())) {
                    speedTest = snapshot;
                    kind = "speed_test";
                } else {
                    if (store != null) snapshot.put("peer_device_id", store.getSelectedDeviceId());
                    tunnel = snapshot;
                    kind = "tunnel";
                }
                if (events != null) events.success(event(kind, snapshot));
            } catch (Exception error) {
                android.util.Log.e("FlutterClient", "Cannot read tunnel state", error);
            }
        }
    };

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        store = new SessionStore(this);
        api = new ApiClient(store);
        DeviceIdentity.init(getApplicationContext());
        IntentFilter filter = new IntentFilter(WgvpnService.ACTION_STATUS);
        filter.addAction(WgvpnService.ACTION_SPEED_RESULT);
        ContextCompat.registerReceiver(this, receiver,
                filter, InternalBroadcasts.PERMISSION,
                null, ContextCompat.RECEIVER_NOT_EXPORTED);
        startService(new Intent(this, WgvpnService.class).setAction(WgvpnService.ACTION_QUERY));
        if (store.load() != null) startPresence();
    }

    @Override public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        new EventChannel(engine.getDartExecutor().getBinaryMessenger(), "top.p2premote/events")
                .setStreamHandler(new EventChannel.StreamHandler() {
                    @Override public void onListen(Object arguments, EventChannel.EventSink sink) {
                        events = sink;
                        try {
                            sink.success(event("tunnel", tunnel));
                            sink.success(event("speed_test", speedTest));
                        } catch (Exception error) {
                            sink.error("EVENT_FAILED", error.getMessage(), null);
                        }
                    }
                    @Override public void onCancel(Object arguments) { events = null; }
                });
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), "top.p2premote/client")
                .setMethodCallHandler((call, result) -> {
                    if (!"command".equals(call.method)) { result.notImplemented(); return; }
                    try {
                        JSONObject request = new JSONObject((String) call.arguments);
                        if ("RequestNotificationPermission".equals(request.getString("t"))) {
                            requestNotifications(result);
                        } else if ("StartActiveTunnelJob".equals(request.getString("t"))) {
                            connect(request.getJSONObject("c"), result);
                        } else {
                            executor.execute(() -> {
                                try {
                                    Object value = execute(request);
                                    String reply = response(value);
                                    runOnUiThread(() -> result.success(reply));
                                } catch (Exception error) {
                                    runOnUiThread(() -> result.error("COMMAND_FAILED", error.getMessage(), null));
                                }
                            });
                        }
                    } catch (Exception error) {
                        result.error("COMMAND_FAILED", error.getMessage(), null);
                    }
                });
    }

    private Object execute(JSONObject request) throws Exception {
        JSONObject data = request.optJSONObject("c");
        switch (request.getString("t")) {
            case "Status": {
                Session session = store.load();
                JSONObject state = new JSONObject();
                state.put("logged_in", session != null);
                state.put("locale", getSharedPreferences("flutter_client", MODE_PRIVATE)
                        .getString("locale", "zh-CN"));
                state.put("device_id", session == null ? 0 : session.deviceId);
                state.put("mobile_tunnel", tunnel);
                state.put("speed_test", speedTest);
                return state;
            }
            case "Login":
                api.login("https://cli.p2premote.top", data.getString("identifier"), data.getString("password"));
                api.registerCurrentDevice(this);
                runOnUiThread(this::startPresence);
                return JSONObject.NULL;
            case "GetDeviceList": {
                JSONArray devices = new JSONArray();
                for (DeviceItem device : api.listDevices()) {
                    devices.put(new JSONObject().put("device_id", device.id)
                            .put("device_name", device.name).put("device_uuid", device.uuid)
                            .put("device_type", device.type).put("status", device.status)
                            .put("wake_available", device.wakeAvailable)
                            .put("device_alias", device.alias)
                            .put("lan_ip", device.lanIp).put("public_ip", device.publicIp)
                            .put("system_version", device.systemVersion)
                            .put("client_version", device.clientVersion)
                            .put("service_port", device.servicePort)
                            .put("remote_access", new JSONObject()
                                    .put("protocol", device.remoteAccessProtocol)
                                    .put("enabled", device.remoteAccessEnabled)
                                    .put("port", device.remoteAccessPort)));
                }
                return devices;
            }
            case "RegisterDevice":
                api.registerCurrentDevice(this);
                runOnUiThread(this::startPresence);
                return JSONObject.NULL;
            case "WakeDevice":
                return api.wakeDevice(data.getLong("device_id"));
            case "SendVerificationCode":
                api.sendVerificationCode("https://cli.p2premote.top",
                        data.getString("email"), data.getString("purpose"));
                return JSONObject.NULL;
            case "RegisterByEmailCode":
                api.registerByEmail("https://cli.p2premote.top", data.getString("username"),
                        data.getString("email"), data.getString("password"),
                        data.getString("verification_code"), data.optString("invite_code"));
                return JSONObject.NULL;
            case "ResetPasswordByEmailCode":
                api.resetPassword("https://cli.p2premote.top", data.getString("email"),
                        data.getString("verification_code"), data.getString("new_password"));
                return JSONObject.NULL;
            case "UpdateDeviceAlias":
                api.updateDeviceAlias(data.getLong("device_id"), data.getString("alias"));
                return JSONObject.NULL;
            case "GetConnectionPreferences": {
                ConnectionPreferences preferences = ConnectionPreferences.load(this);
                return new JSONObject().put("prefer_ipv6", preferences.ipv6).put("prefer_tcp", preferences.tcp);
            }
            case "SetLocale":
                if (!getSharedPreferences("flutter_client", MODE_PRIVATE).edit()
                        .putString("locale", data.getString("locale")).commit()) {
                    throw new IllegalStateException("语言设置保存失败");
                }
                return JSONObject.NULL;
            case "SaveConnectionPreferences":
                if (!new ConnectionPreferences(data.getBoolean("prefer_ipv6"),
                        data.getBoolean("prefer_tcp")).save(this)) {
                    throw new IllegalStateException("连接偏好保存失败");
                }
                return JSONObject.NULL;
            case "DisconnectActiveTunnel":
                startService(new Intent(this, WgvpnService.class).setAction(WgvpnService.ACTION_STOP));
                return JSONObject.NULL;
            case "RefreshTunnelStatus":
                startService(new Intent(this, WgvpnService.class).setAction(WgvpnService.ACTION_QUERY));
                return JSONObject.NULL;
            case "TestTunnelSpeed":
                startService(new Intent(this, WgvpnService.class).setAction(WgvpnService.ACTION_TEST_SPEED));
                return JSONObject.NULL;
            case "Logout":
                speedTest = new JSONObject();
                startService(new Intent(this, WgvpnService.class).setAction(WgvpnService.ACTION_STOP));
                startService(new Intent(this, PresenceService.class).setAction(PresenceService.ACTION_STOP));
                store.clear();
                return JSONObject.NULL;
            default:
                throw new IllegalArgumentException("此平台尚未接入该操作");
        }
    }

    private void connect(JSONObject data, MethodChannel.Result result) throws Exception {
        if (pendingResult != null) throw new IllegalStateException("正在等待 VPN 授权");
        store.setSelectedDeviceId(data.getLong("peer_device_id"));
        speedTest = new JSONObject();
        Intent intent = new Intent(this, WgvpnService.class).setAction(WgvpnService.ACTION_START)
                .putExtra(WgvpnService.EXTRA_DEVICE_ID, data.getLong("peer_device_id"))
                .putExtra(WgvpnService.EXTRA_DEVICE_UUID, data.getString("peer_device_uuid"))
                .putExtra(WgvpnService.EXTRA_DEVICE_NAME, data.optString("peer_device_name", ""));
        Intent permission = VpnService.prepare(this);
        if (permission == null) {
            ContextCompat.startForegroundService(this, intent);
            result.success(response(JSONObject.NULL));
        } else {
            pendingTunnel = intent;
            pendingResult = result;
            startActivityForResult(permission, VPN_REQUEST);
        }
    }

    @Override protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode != VPN_REQUEST || pendingResult == null) return;
        MethodChannel.Result result = pendingResult;
        Intent intent = pendingTunnel;
        pendingResult = null;
        pendingTunnel = null;
        try {
            if (resultCode == Activity.RESULT_OK) {
                ContextCompat.startForegroundService(this, intent);
                result.success(response(JSONObject.NULL));
            } else result.error("VPN_PERMISSION_DENIED", "VPN 授权已取消", null);
        } catch (Exception error) {
            result.error("VPN_START_FAILED", error.getMessage(), null);
        }
    }

    private void startPresence() {
        ContextCompat.startForegroundService(this,
                new Intent(this, PresenceService.class).setAction(PresenceService.ACTION_START));
    }

    private void requestNotifications(MethodChannel.Result result) throws Exception {
        if (Build.VERSION.SDK_INT < 33 ||
                checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
            result.success(response(true));
            return;
        }
        if (notificationResult != null) throw new IllegalStateException("正在等待通知授权");
        notificationResult = result;
        requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, NOTIFICATION_REQUEST);
    }

    @Override public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(requestCode, permissions, results);
        if (requestCode == NOTIFICATION_REQUEST && notificationResult != null) {
            MethodChannel.Result result = notificationResult;
            notificationResult = null;
            try {
                result.success(response(results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED));
            } catch (Exception error) {
                result.error("NOTIFICATION_PERMISSION_FAILED", error.getMessage(), null);
            }
        }
    }

    private static String response(Object value) throws Exception {
        return new JSONObject().put("t", "CommandResponse").put("c",
                new JSONObject().put("ok", true).put("data", value)).toString();
    }

    private static String event(String kind, JSONObject value) throws Exception {
        return new JSONObject().put("kind", kind).put("data", value).toString();
    }

    @Override protected void onDestroy() {
        unregisterReceiver(receiver);
        events = null;
        if (notificationResult != null) {
            notificationResult.error("ACTIVITY_CLOSED", "通知授权窗口已关闭", null);
            notificationResult = null;
        }
        if (pendingResult != null) {
            pendingResult.error("ACTIVITY_CLOSED", "VPN 授权窗口已关闭", null);
            pendingResult = null;
        }
        executor.shutdown();
        super.onDestroy();
    }
}
