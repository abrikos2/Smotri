package com.smotri.tv.navigation

import android.net.Uri
import com.smotri.tv.recentTitles
import com.smotri.tv.model.libraryKey
import kotlinx.coroutines.flow.first
import androidx.compose.runtime.Composable
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.launch
import androidx.compose.runtime.collectAsState
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.playback.UnifiedCatalog
import com.smotri.tv.ui.MainScreen
import com.smotri.tv.ui.PlayerScreen
import com.smotri.tv.ui.SettingsScreen
import com.smotri.tv.ui.TitleDetailScreen
import com.smotri.tv.viewmodel.MainViewModel
import com.smotri.tv.viewmodel.PlayerViewModel
import com.smotri.tv.viewmodel.TitleDetailViewModel
import androidx.lifecycle.viewmodel.compose.viewModel
import com.smotri.tv.network.CatalogRepository
// Keep the same clients across activity recreation and wait for stored credentials before the first request.
internal class CatalogGraph : ViewModel() {
    val directory = CatalogRepository()
    val playback = UnifiedCatalog(directory)
    val ready = MutableStateFlow(false)

    init {
        viewModelScope.launch {
            combine(AppDataStore.yummyAppKey, AppDataStore.animeGoSession) { key, cookie -> key to cookie }
                .distinctUntilChanged().collect { (key, cookie) ->
                    directory.go.session = cookie
                    directory.yummy.updateAppKey(key)
                    invalidate()
                    ready.value = true
                }
        }
    }

    fun invalidate() {
        playback.invalidate()
        directory.clear()
    }
}

@Composable
fun AppNavHost(request: android.content.Intent? = null, consumed: () -> Unit = {}) {
    val navController = rememberNavController()

    // История просмотра
    val historyState = AppDataStore.watchHistory.collectAsState(initial = emptyList())
    val history = historyState.value

    val graph = viewModel<CatalogGraph>()
    if (!graph.ready.collectAsState().value) return
    val directory = graph.directory
    val unifiedCatalog = graph.playback

    androidx.compose.runtime.LaunchedEffect(request) {
        val key = request?.getStringExtra("resume_title") ?: return@LaunchedEffect
        val item = AppDataStore.watchHistory.first().recentTitles().find { it.libraryKey == key }
        consumed()
        if (item != null) {
            val id = Uri.encode(item.sourceId ?: item.releaseId.toString())
            navController.navigate("player?source=${Uri.encode(item.source)}&titleId=$id&episodeNumber=${item.episodeNumber}&playbackOptionId=") {
                popUpTo("main")
            }
        }
    }

    NavHost(navController = navController, startDestination = "main") {
        composable(route = "main") {
            val mainViewModel = viewModel<MainViewModel> { MainViewModel(directory) }
            MainScreen(
                onNavigateToDetail = { titleId, source ->
                    navController.navigate("detail/${Uri.encode(titleId)}/${Uri.encode(source)}")
                },
                onAccount = { navController.navigate("account") },
                onNavigateToSettings = {
                    navController.navigate("settings")
                },
                viewModel = mainViewModel,
                history = history
            )
        }
        composable(route = "detail/{titleId}/{source}") {
            val titleId = it.arguments?.getString("titleId") ?: ""
            val source = it.arguments?.getString("source") ?: ""
            val viewModel = viewModel<TitleDetailViewModel> { TitleDetailViewModel(titleId, source, unifiedCatalog) }
            TitleDetailScreen(
                viewModel = viewModel,
                onBack = { navController.popBackStack() },
                onOpenTitle = { item ->
                    navController.navigate("detail/${Uri.encode(item.id)}/${Uri.encode(item.source)}")
                },
                onPlayEpisode = { episodeNumber, playbackOption ->
                    val optionId = playbackOption?.id ?: ""
                    navController.navigate("player?source=${Uri.encode(source)}&titleId=${Uri.encode(titleId)}&episodeNumber=$episodeNumber&playbackOptionId=${Uri.encode(optionId)}")
                }
            )
        }
        composable(route = "player?source={source}&titleId={titleId}&episodeNumber={episodeNumber}&playbackOptionId={playbackOptionId}") {
            val source = it.arguments?.getString("source") ?: ""
            val titleId = it.arguments?.getString("titleId") ?: ""
            val episodeNumber = it.arguments?.getString("episodeNumber")?.toDoubleOrNull() ?: 1.0
            val playbackOptionId = it.arguments?.getString("playbackOptionId")?.takeIf { it.isNotEmpty() }
            val viewModel = viewModel<PlayerViewModel> {
                PlayerViewModel(source, titleId, episodeNumber, playbackOptionId, unifiedCatalog)
            }
            PlayerScreen(
                viewModel = viewModel,
                onBack = { navController.popBackStack() }
            )
        }
        composable(route = "settings") {
            SettingsScreen(onBack = { navController.popBackStack() }, onCacheCleared = graph::invalidate)
        }
        composable(route = "account") {
            com.smotri.tv.ui.AccountScreen(onBack = { navController.popBackStack() })
        }
    }
}
