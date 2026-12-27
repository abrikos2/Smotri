import SwiftUI
import AppKit

struct AccountPanel<Content: View>: View {
    let provider: String
    let busy: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Аккаунт \(provider)").font(.system(size: 21, weight: .medium))
                Spacer()
                Button("Закрыть") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(busy)
            }
            Divider()
            content()
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.large)
        .tint(SmotriTheme.accent)
        .padding(24)
        .frame(width: 472, alignment: .leading)
        .background(SmotriTheme.surface)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(busy)
    }
}

struct AccountFields: View {
    @Binding var login: String
    @Binding var password: String
    let busy: Bool
    let submit: () -> Void

    var body: some View {
        Group {
            TextField("Логин или почта", text: $login)
            SecureField("Пароль", text: $password)
        }
        .disabled(busy)
        Text("Пароль используется только для входа и не сохраняется.")
            .font(.caption).foregroundStyle(.secondary)
        HStack {
            Button("Войти", action: submit)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(login.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty || busy)
            if busy { ProgressView().controlSize(.small) }
        }
    }
}

struct YummySettingsView: View {
    let service: YummyAnime
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var login = ""
    @State private var password = ""
    @State private var signingIn = false
    @State private var error: String?
    @State private var editingKey = false

    var body: some View {
        AccountPanel(provider: "YummyAnime", busy: signingIn) {
            if !service.hasKey || editingKey {
                Text("Встроенный ключ можно заменить своим ключом YummyAnime.")
                    .foregroundStyle(.secondary)
                Link("Создать приложение на сайте", destination: URL(string: "https://yummyani.me/dev/applications")!)
                SecureField("Ключ приложения", text: $key)
                HStack {
                    Button("Сохранить") {
                        do {
                            try service.saveKey(key)
                            key = ""
                            editingKey = false
                            error = nil
                        } catch { self.error = "Не удалось сохранить ключ" }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if service.hasKey {
                        Button("Отмена") { editingKey = false; key = "" }
                        if !service.usesPublicKey {
                            Button("Вернуть встроенный ключ") {
                                do { try service.deleteKey(); key = ""; editingKey = false; error = nil }
                                catch { self.error = "Не удалось восстановить ключ" }
                            }
                        }
                    }
                }
            } else if service.isSignedIn {
                Text("Вход выполнен. Избранное, списки и история синхронизируются с YummyAnime.")
                    .foregroundStyle(.secondary)
                Button("Выйти", role: .destructive) {
                    do { try service.logout(); dismiss() }
                    catch { self.error = "Не удалось выйти из аккаунта" }
                }
            } else {
                AccountFields(login: $login, password: $password, busy: signingIn) {
                    let entered = password
                    password = ""
                    signingIn = true
                    Task {
                        defer { signingIn = false }
                        do {
                            try await service.login(login: login.trimmingCharacters(in: .whitespacesAndNewlines), password: entered)
                            error = nil
                            dismiss()
                        } catch { self.error = "Проверьте ключ, логин и пароль YummyAnime." }
                    }
                }
                Button("Изменить ключ приложения") { editingKey = true; error = nil }
                    .disabled(signingIn)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .onDisappear { key = ""; password = "" }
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
        AccountPanel(provider: "AniLiberty", busy: creatingCode || account.loading) {
            if account.token != nil {
                Text("Вы вошли в аккаунт. Избранное доступно в каталоге.")
                    .foregroundStyle(.secondary)
                if let warning = account.warning {
                    Text(warning).font(.caption).foregroundStyle(.orange)
                }
                Button("Выйти", role: .destructive) { account.logout(); dismiss() }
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
                    AccountFields(login: $login, password: $password, busy: account.loading) {
                        let entered = password
                        password = ""
                        Task {
                            let success = await account.login(login: login.trimmingCharacters(in: .whitespacesAndNewlines),
                                                              password: entered)
                            if success && account.warning == nil { dismiss() }
                        }
                    }
                    if let error = account.error {
                        Text(error).font(.caption).foregroundStyle(.red)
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
        .onDisappear { password = "" }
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

