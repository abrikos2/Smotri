import SwiftUI
import AppKit

struct YummySettingsView: View {
    let service: YummyAnime
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var key = ""
    @State private var login = ""
    @State private var password = ""
    @State private var signingIn = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("YummyAnime").font(.title2.bold())
                Spacer()
                Button("Закрыть") { dismiss() }
            }
            Text("Для доступа к YummyAnime нужен ключ вашего приложения. Smotri хранит его локально на этом Mac.")
                .foregroundStyle(.secondary)
            Button("Создать приложение на сайте") {
                if let url = URL(string: "https://yummyani.me/dev/applications") { openURL(url) }
            }
            SecureField("Публичный ключ приложения", text: $key)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Сохранить") {
                    do {
                        try service.saveKey(key)
                        key = ""
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent)
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if service.hasKey {
                    Button("Удалить ключ") {
                        do { try service.deleteKey(); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
            Divider()
            Text("Аккаунт YummyAnime").font(.headline)
            if service.isSignedIn {
                Text("Аккаунт подключён").foregroundStyle(.secondary)
                Button("Выйти из YummyAnime") {
                    do { try service.logout() }
                    catch { self.error = error.localizedDescription }
                }
            } else {
                TextField("Почта", text: $login)
                SecureField("Пароль", text: $password)
                Button("Войти в YummyAnime") {
                    signingIn = true
                    Task {
                        defer { signingIn = false; password = "" }
                        do {
                            try await service.login(login: login, password: password)
                            error = nil
                        } catch {
                            self.error = "Не удалось войти: \(error.localizedDescription)"
                        }
                    }
                }
                .disabled(!service.hasKey || login.isEmpty || password.isEmpty || signingIn)
                if signingIn { ProgressView().controlSize(.small) }
            }
            Text("После входа Smotri синхронизирует историю просмотра с YummyAnime.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 460)
    }
}

struct AccountView: View {
    private enum Method: String, CaseIterable {
        case password = "Почта и пароль"
        case website = "Через сайт"
    }

    let account: AniLibertyAccount
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var method: Method = .password
    @State private var login = ""
    @State private var password = ""
    @State private var authorization: DeviceAuthorization?
    @State private var siteError: String?
    @State private var creatingCode = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Аккаунт AniLiberty").font(.title2.bold())
                Spacer()
                Button("Закрыть") { dismiss() }
            }
            if account.token != nil {
                Text("Вы вошли в аккаунт. Избранное доступно в каталоге.")
                    .foregroundStyle(.secondary)
                if let warning = account.warning {
                    Text(warning).font(.caption).foregroundStyle(.orange)
                }
                Button("Выйти") { account.logout(); dismiss() }
            } else {
                Picker("Способ входа", selection: $method) {
                    ForEach(Method.allCases, id: \.self) { method in
                        Text(method.rawValue).tag(method)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(creatingCode || account.loading)
                .onChange(of: method) { _, _ in
                    authorization = nil
                    password = ""
                    siteError = nil
                    account.error = nil
                }
                if method == .password {
                    TextField("Почта или логин", text: $login)
                    SecureField("Пароль", text: $password)
                    Text("Пароль не сохраняется. Сессия хранится в настройках приложения.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let error = account.error {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                    HStack {
                        Button("Войти") {
                            Task {
                                let success = await account.login(login: login, password: password)
                                password = ""
                                if success && account.warning == nil { dismiss() }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(login.isEmpty || password.isEmpty || account.loading)
                        if account.loading { ProgressView().controlSize(.small) }
                    }
                } else {
                    Text("Войдите на сайте AniLiberty и введите код для привязки устройства.")
                        .foregroundStyle(.secondary)
                    if let authorization {
                        Button {
                            copyAuthorizationCode(authorization.code)
                        } label: {
                            Text(authorization.code)
                                .font(.system(size: 32, weight: .bold, design: .monospaced))
                        }
                        .buttonStyle(.plain)
                        .help("Скопировать код")
                        Text("Код скопирован. Нажмите на него, чтобы скопировать снова.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Код действует до \(authorization.expiresAt.formatted(date: .omitted, time: .shortened)).")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Я подтвердил код на сайте") {
                            Task { await finishWebsiteLogin(authorization) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(creatingCode)
                        if creatingCode { ProgressView().controlSize(.small) }
                        Button("Открыть сайт ещё раз") { openDevicePage() }
                        Button("Отменить") { self.authorization = nil }
                            .disabled(creatingCode)
                    } else {
                        Button("Получить код и открыть сайт") {
                            Task { await startWebsiteLogin() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(creatingCode)
                        if creatingCode { ProgressView().controlSize(.small) }
                    }
                    if let siteError { Text(siteError).font(.caption).foregroundStyle(.red) }
                }
            }
        }
        .padding(24)
        .frame(width: 460)
        
    }

    private func startWebsiteLogin() async {
        creatingCode = true
        siteError = nil
        defer { creatingCode = false }
        do {
            let result = try await account.startDeviceAuthorization()
            authorization = result
            copyAuthorizationCode(result.code)
            openDevicePage()
        } catch {
            siteError = "Не удалось получить код: \(error.localizedDescription)"
        }
    }

    private func copyAuthorizationCode(_ code: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
    }

    private func openDevicePage() {
        guard let url = URL(string: "https://www.aniliberty.top/auth/otp/link-device") else { return }
        openURL(url)
    }

    private func finishWebsiteLogin(_ authorization: DeviceAuthorization) async {
        guard Date() < authorization.expiresAt else {
            self.authorization = nil
            siteError = "Срок действия кода истёк. Получите новый код."
            return
        }
        creatingCode = true
        siteError = nil
        defer { creatingCode = false }
        do {
            if try await account.completeDeviceAuthorization(authorization) {
                dismiss()
            } else {
                siteError = "Код ещё не подтверждён на сайте."
            }
        } catch {
            siteError = "Не удалось завершить вход. Проверьте код на сайте и повторите попытку."
        }
    }
}

