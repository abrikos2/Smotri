"use strict";
const byId = id => document.getElementById(id);
const {provider, key, public: serverKey} = document.body.dataset;
const service = byId("provider"), button = byId("submit"), form = byId("form"), message = byId("message");
const pin = byId("pin"), login = byId("login"), password = byId("password"), appKey = byId("appkey");
if (provider) {
    service.value = provider;
    byId("services").hidden = true;
    document.querySelector("h1").textContent = "Вход в " + provider;
}
if (/^#\d{6}$/.test(location.hash)) {
    pin.value = location.hash.slice(1);
    byId("pinLabel").hidden = true;
    history.replaceState(null, "", "/");
}
function update() {
    const needKey = service.value === "YummyAnime" && key !== "true";
    const only = needKey && byId("only").checked;
    byId("onlyLabel").hidden = byId("keyLabel").hidden = !needKey;
    appKey.required = needKey;
    byId("credentials").hidden = only;
    login.required = password.required = !only;
    button.textContent = only ? "Сохранить на ТВ" : "Войти на ТВ";
    button.disabled = false;
}
service.onchange = () => { password.value = login.value = appKey.value = ""; update(); };
byId("only").onchange = update;
const encode = data => btoa(String.fromCharCode(...data));
form.onsubmit = async event => {
    event.preventDefault();
    if (button.disabled) return;
    button.disabled = true;
    button.textContent = "Подключение…";
    message.textContent = "";
    try {
        const pair = nacl.box.keyPair(), nonce = nacl.randomBytes(nacl.box.nonceLength);
        const remote = Uint8Array.from(atob(serverKey), c => c.charCodeAt(0));
        const values = {provider: login.required ? service.value : "key", pin: pin.value,
            login: login.required ? login.value.trim() : "", password: login.required ? password.value : "",
            key: appKey.required ? appKey.value.trim() : ""};
        const payload = nacl.box(new TextEncoder().encode(JSON.stringify(values)), nonce, remote, pair.secretKey);
        password.value = "";
        const response = await fetch("/login", {method:"POST", credentials:"omit", redirect:"error",
            headers:{"Content-Type":"application/json"},
            body:JSON.stringify({sender:encode(pair.publicKey),nonce:encode(nonce),payload:encode(payload)})});
        message.textContent = (await response.text()) || "Не удалось подключиться к ТВ";
        if (response.ok) {
            form.reset();
            form.hidden = true;
            message.className = "success";
            byId("subtitle").textContent = "Вернитесь к телевизору. Эту вкладку можно закрыть.";
        } else if (response.status === 403) {
            byId("pinLabel").hidden = false;
            pin.value = "";
            pin.focus();
        }
    } catch {
        message.textContent = "Нет связи с ТВ. Откройте на телевизоре новый код и повторите вход.";
    } finally { update(); }
};
if (window.nacl && window.crypto) update();
else message.textContent = "Откройте страницу в современном браузере.";
