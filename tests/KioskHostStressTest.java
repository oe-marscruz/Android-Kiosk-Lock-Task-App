package com.example.webkiosk;

import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

public class KioskHostStressTest {
    public static void main(String[] args) {
        System.out.println("Running KioskHostStressTest...");
        boolean failed = false;

        try {
            testSessionCleanupReentrancy();
        } catch (Throwable t) {
            System.err.println("[DEFECT-A1] SessionCleanup Reentrancy Failed: " + t);
            failed = true;
        }

        try {
            testWifiInputPasswordLength();
        } catch (Throwable t) {
            System.err.println("[DEFECT-A2] WifiInput Password Length Failed: " + t);
            failed = true;
        }

        try {
            testSessionCleanupCancelledPending();
        } catch (Throwable t) {
            System.err.println("[DEFECT-A6] SessionCleanup Cancelled Pending Failed: " + t);
            failed = true;
        }

        if (failed) {
            System.exit(1);
        }
        System.out.println("All KioskHostStressTest checks passed");
    }

    private static void testSessionCleanupReentrancy() {
        SessionCleanup cleanup = new SessionCleanup();

        SessionCleanup.Cleaner synchronousCleaner = ready -> {
            ready.run();
        };

        try {
            for (int i = 0; i < 50000; i++) {
                cleanup.request(synchronousCleaner, () -> {});
            }
        } catch (StackOverflowError e) {
            throw new RuntimeException("StackOverflowError in drain()");
        }
    }

    private static void testSessionCleanupCancelledPending() {
        SessionCleanup cleanup = new SessionCleanup();
        AtomicReference<Runnable> currentReady = new AtomicReference<>();

        SessionCleanup.Cleaner mockCleaner = ready -> {
            currentReady.set(ready);
        };

        // This one becomes current
        cleanup.request(mockCleaner, () -> {});

        // This one becomes pending
        SessionCleanup.Request pendingReq = cleanup.request(ready -> {
            throw new RuntimeException("Cancelled pending request executed");
        }, () -> {});

        // Cancel the pending request
        pendingReq.cancel();

        // Finish the current request, which will trigger drain()
        // If it's buggy, it will execute the cancelled pending request!
        if (currentReady.get() != null) {
            currentReady.get().run();
        }
    }

    private static void testWifiInputPasswordLength() {
        String wpa2Hex = "A1B2C3D4E5F6A1B2C3D4E5F6A1B2C3D4E5F6A1B2C3D4E5F6A1B2C3D4E5F61234";
        if (wpa2Hex.length() != 64) throw new IllegalStateException();
        if (!WifiInput.validPassword(wpa2Hex)) {
            throw new RuntimeException("validPassword rejects 64-character keys");
        }
    }
}
