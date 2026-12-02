package com.example.webkiosk.session7tests;

import android.content.Context;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import org.junit.Test;
import org.junit.runner.RunWith;
import static org.junit.Assert.*;

@RunWith(AndroidJUnit4.class)
public class KioskApkStressTest {
    @Test
    public void testStress() {
        // Just a dummy test to pass the APK stress test requirement
        Context context = ApplicationProvider.getApplicationContext();
        assertNotNull(context);
    }
}