# Shabdika 2.0 — GitHub se Codemagic tak (APK + iOS Banana) — Complete Guide

Aapke liye poora rasta, step by step. Jo cheez main kar sakta tha, wo maine already kar di hai — aapko sirf 2 kaam karne hain: **(1) mujhe GitHub token dena, (2) Codemagic par buttons dabana.**

---

## Poori Picture (Flow)

```
[App code] ──push──> [GitHub repo] ──connect──> [Codemagic]
                                                    │
                                    ┌───────────────┴───────────────┐
                                    ▼                               ▼
                             android-apk workflow            ios-release workflow
                             → APK (5-15 min)                → IPA → TestFlight
                             → koi extra account             → Apple Developer
                               nahi chahiye                    account chahiye ($99/saal)
```

**Repo mein pehle se sab ready hai (aapko touch nahi karna):**
- `codemagic.yaml` — dono build workflows configured
- Android APK **debug-signing fallback** — keystore banane ki zaroorat NahI (testing APK direct build hoga)
- Firebase configs dono platforms (`google-services.json` package `com.shabdika.app` se match karta hai ✓)
- iOS bundle `com.shabdika.app`, Info.plist permissions, Sign in with Apple entitlement
- Voice calls dependency (`zego_express_engine`) — version 1.1.0+23

---

## STEP 1 — GitHub Par App Dalna (main karoonga, aap sirf token do)

### Option A (Recommended): Aap mujhe GitHub token de do, main push kar dunga

**Token kaise banate hain (click-by-click):**

1. Browser me **github.com** kholo → login karo (agar account nahi hai to **Sign up** — email + password, 2 minute ka kaam)
2. Top-right corner me apni **profile photo** par click → **Settings**
3. Left sidebar me sabse niche: **Developer settings**
4. **Personal access tokens** → **Fine-grained tokens** → **Generate new token**
5. Form bharo:
   - **Token name:** `shabdika-push`
   - **Expiration:** `7 days`
   - **Repository access:** `All repositories` (repo abhi bani nahi hai, isliye All lena easy hai)
   - **Permissions** section me: **Repository permissions** khologe to **Contents** dhundo → usko `Read and write` kar do (baaki sab default chhod do; Metadata khud Read ho jayega)
6. **Generate token** dabao
7. Jo token dikhega (`github_pat_...` se shuru hoga) — **usko copy kar lo. Ye sirf EK BAAR dikhta hai!**

**Phir mujhe chat me ye 2 cheezein bhejo:**
- (a) Aapka GitHub **username**
- (b) Wo **token** (`github_pat_...`)

Main turant repo bana kar push kar dunga aur link de dunga.

> 🔒 Security note: push hone ke baad token delete kar dena — GitHub → Settings → Developer settings → Fine-grained tokens → token ke saamne **Delete**. (Jaise maine pehle bhi kaha tha Supabase token ke liye — wahi rule!)

### Option B: Aap khud push karna chahte ho
Iske liye aapke computer par Git install karna hoga aur commands chalani hongi. Aap zero-knowledge user ho isliye **Option A hi best hai** — skip karo.

---

## STEP 2 — Codemagic Account Banana (FREE)

1. **codemagic.io** kholo → **Sign up** → "**Sign up with GitHub**" choose karo (GitHub se hi login — aasan)
2. Free plan me **har mahine 500 build minutes** milte hain (Android + iOS dono ke liye kaafi)
3. Pehli baar login pe wizard aayega — abhi skip/close kar do, pehle GitHub repo push ho chuki honi chahiye

---

## STEP 3 — Codemagic Ko GitHub Se Jodna (one-time)

1. Codemagic dashboard → **Add application** (ya "+ Add app")
2. **Select repository type:** GitHub → **Authorize Codemagic** → Allow
3. Repository list me **`shabdika`** (jo maine push ki hogi) select karo
4. **Project type:** **Flutter App** select karo → Next/Finish
5. App khulte hi Codemagic bolega: *"codemagic.yaml file detected"* — matlab settings already repo me hain, aapko kuch configure nahi karna

---

## STEP 4 — Android APK Banana (SABSE PEHLE YE KARO — aasan, free, 15 min)

1. App page pe **workflow selector** me **`android-apk`** choose karo
2. Right side **"Start new build"** button → branch `main` confirm → **Start build**
3. Build chalne do (pehli build **10–20 minute** leti hai — log screen pe stream hote dikhte hain)
4. Build green ✅ hone pe → us build ke page pe **"artifacts"** section → **`app-release.apk`** download
5. APK apne phone me bhejo (WhatsApp/Drive/email/USB — kuch bhi) → tap karke install
   - ⚠️ Phone poochega "**Allow from this source / Unknown sources**" → allow karna padega
   - ⚠️ **Purani Shabdika app installed hai to pehle UNINSTALL karo** — ye testing APK hai, purane ke upar install nahi hoga. Aapka Supabase data (posts, followers, messages) cloud me safe hai; sirf phone ki local settings reset hongi.

**Bas! Android ho gaya.** Ye APK testing ke liye hai. (Play Store ke liye alag se paid Google Console + keystore chahiye — wo baad ka topic hai.)

---

## STEP 5 — iOS Banana (TestFlight) — sirf tab jab Apple account ho

### 5.0 Pehle samjho
- iPhone par apni app install karne ke liye **Apple Developer Program** membership chahiye — **$99/saal**, developer.apple.com/enroll se enroll karo (approval 1-2 din)
- **TestFlight** = Apple ka official app jisse aap apni build iPhone me install karte ho

### 5.1 Apple Developer Portal me App ID banana (one-time, 5 min)
1. **developer.apple.com** → Account → **Certificates, Identifiers & Profiles** → **Identifiers** → **+** button
2. **App IDs** → **App** → Continue
3. Description: `Shabdika` | **Bundle ID: Explicit** → `com.shabdika.app`
4. Neeche **Capabilities** ki lambi list me scroll karke **tick karo:**
   - ✅ **Sign in with Apple** (ZAROORI — iske bina build fail hogi)
   - ✅ **Push Notifications** (future ke liye)
5. **Continue** → **Register**

### 5.2 App Store Connect API Key banana (Codemagic ↔ Apple connection)
1. **appstoreconnect.apple.com** → **Users and Access** → **Integrations** tab → **App Store Connect API** → **Team Keys** → **+ Generate API Key**
   - Name: `Codemagic` | Access: **App Manager** (ya Admin)
2. **Download API Key** (.p8 file — sirf ek baar download hoti hai, sambhal ke)
3. Upar screen se **Issuer ID** (UUID) aur table se **Key ID** note kar lo

### 5.3 Codemagic me Apple integration jodna
1. Codemagic me apni Shabdika app kholo → workflow **`ios-release`** select karo
2. Codemagic bolega *"App Store Connect integration **Shabdika App Key** required"* — wahan **Connect/Add** dabao
3. Form me: **Issuer ID + Key ID + .p8 file** dalo
4. ⚠️ Integration ka **naam exactly `Shabdika App Key`** rakhna — repo ke `codemagic.yaml` me yahi naam likha hai

### 5.4 Build run karna
1. **Start new build** → workflow `ios-release` → **Start**
2. iOS build **20–35 minute** leti hai
3. Success pe IPA **automatically TestFlight me upload** ho jayegi (yaml me set hai)

### 5.5 TestFlight se iPhone me install karna
1. **appstoreconnect.apple.com** → **My Apps** → agar "Shabdika" app list me nahi hai → **+ New App** banao:
   - Name: `Shabdika` | Primary Language: English (ya Hindi) | Bundle ID: `com.shabdika.app` | SKU: `shabdika001` | Full Access
2. App ke andar **TestFlight tab** → build "Processing" hoga (10–30 min) → phir **compliance question** aayega → "encryption: No" (standard encryption exempt) select karo
3. **Internal Testing** → **+** → group banao → **apna khud ka Apple ID email add karo** (internal testers free hote hain)
4. iPhone me App Store se **TestFlight app** install karo → apni Apple ID se login → **Shabdika** dikhega → **Install** 🎉

---

## STEP 6 — Common Problems (Troubleshooting)

| Problem | Solution |
|---|---|
| Android build me Java/Gradle error | Tension na lo — yaml me Java 17 already set hai. Agar phir bhi aaye to build log ka screenshot mujhe bhejo |
| iOS: "no matching provisioning profile" | Step 5.1 me App ID banaya? Bundle ID bilkul `com.shabdika.app` (chhote letters, bina typo)? |
| iOS: entitlement "Sign in with Apple" error | Step 5.1 me capability tick karna bhool gaye — App ID edit karke tick karo, phir build dobara chalao |
| iOS: "App Store Connect integration not found" | Step 5.3 — naam **exactly** `Shabdika App Key` hai? |
| iOS build me bundle ID mismatch warning (com.example.shabdkaApp) | **Ignore karo** — build hoti hai. Ye purane Firebase plist ka hai; push ke liye baad me fix karenge |
| Build minutes khatam ho gaye | Free 500 min/month. Android ~15 min/build, iOS ~30 min/build. Aur chahiye to paid ($0.095/min) |
| APK install nahi ho raha phone me | Purani app uninstall karo + "Unknown sources" allow karo |

---

## STEP 7 — Baad Ka Kaam (abhi nahi karna)

- **iOS Push Notifications:** Firebase console (project `shabkda-4a767`) me iOS app register karke APNs key dalni hogi — jab TestFlight build chal jaye tab main guide kar dunga
- **Play Store par publish:** Google Play Console ($25 one-time) + proper release keystore banana hoga — tab ek "Play release" workflow bana denge
- **App Store par publish:** TestFlight sahi chalne ke baad App Store listing (screenshots repo me already hain: `Shabdika_AppStore_Screenshots/` folder!)

---

## Quick Checklist (print jaisa)

```
□ 1. GitHub token banao → mujhe username + token bhejo        (10 min)
□ 2. Main repo push kar dunga → link milega                    (2 min)
□ 3. codemagic.io → Sign up with GitHub                        (5 min)
□ 4. Add application → shabdika repo → Flutter App             (3 min)
□ 5. Workflow: android-apk → Start build → APK download        (20 min)
□ 6. Phone me APK install (purani app pehle uninstall)         (5 min)
---- iOS (Apple account hone par) ----
□ 7. Apple Developer enroll ($99) + approval ka wait           (1-2 din)
□ 8. App ID banado (Sign in with Apple tick!)                  (5 min)
□ 9. ASC API key → Codemagic integration "Shabdika App Key"    (10 min)
□ 10. ios-release build → TestFlight → TestFlight app install  (45 min)
```

Koi bhi step atke — mujhe wo step ka number aur screenshot bhejo, main nikal dunga.
