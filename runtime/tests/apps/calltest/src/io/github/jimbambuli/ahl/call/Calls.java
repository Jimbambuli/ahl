package io.github.jimbambuli.ahl.call;

import android.telecom.CallEndpoint;
import android.telecom.Connection;
import android.telecom.ConnectionRequest;
import android.telecom.ConnectionService;
import android.telecom.DisconnectCause;
import android.telecom.PhoneAccountHandle;
import android.telecom.TelecomManager;
import java.util.List;

/** The self-managed ConnectionService of .call. */
public class Calls extends ConnectionService {
    static class Conn extends Connection {
        final Phone p;
        Conn(Phone p, ConnectionRequest r) {
            this.p = p;
            setConnectionProperties(PROPERTY_SELF_MANAGED);
            if (p.holds) setConnectionCapabilities(CAPABILITY_HOLD | CAPABILITY_SUPPORT_HOLD);
            setAudioModeIsVoip(true);
            setAddress(r.getAddress(), TelecomManager.PRESENTATION_ALLOWED);
            setCallerDisplayName("Anna", TelecomManager.PRESENTATION_ALLOWED);
        }
        @Override public void onShowIncomingCallUi() { Phone.log("show incoming"); p.ringing(); }
        @Override public void onAnswer() { Phone.log("telecom answer"); setActive(); p.active(); }
        @Override public void onReject() { Phone.log("telecom reject"); finish(DisconnectCause.REJECTED); }
        @Override public void onDisconnect() { Phone.log("telecom disconnect"); finish(DisconnectCause.LOCAL); }
        @Override public void onHold() { Phone.log("telecom hold"); setOnHold(); p.sound(false); }
        @Override public void onUnhold() { Phone.log("telecom unhold"); setActive(); p.sound(true); }
        @Override public void onSilence() { Phone.log("telecom silence"); }
        @Override public void onCallEndpointChanged(CallEndpoint e) { Phone.log("endpoint " + e.getEndpointType() + " " + e.getEndpointName()); }
        @Override public void onAvailableCallEndpointsChanged(List<CallEndpoint> l) { p.endpoints(l); }
        @Override public void onMuteStateChanged(boolean m) { Phone.log("muted " + m); }
        void finish(int cause) { setDisconnected(new DisconnectCause(cause)); destroy(); p.conn = null; p.ended(); }
    }
    @Override public Connection onCreateIncomingConnection(PhoneAccountHandle h, ConnectionRequest r) {
        Phone p = Phone.of(this);
        p.conn = new Conn(p, r);
        p.conn.setRinging();
        return p.conn;
    }
    @Override public Connection onCreateOutgoingConnection(PhoneAccountHandle h, ConnectionRequest r) {
        Phone p = Phone.of(this);
        p.conn = new Conn(p, r);
        p.conn.setDialing();
        p.conn.setActive();
        p.active();
        return p.conn;
    }
    @Override public void onCreateIncomingConnectionFailed(PhoneAccountHandle h, ConnectionRequest r) { Phone.log("incoming failed"); }
    @Override public void onCreateOutgoingConnectionFailed(PhoneAccountHandle h, ConnectionRequest r) { Phone.log("outgoing failed"); }
}
