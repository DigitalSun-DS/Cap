package main

import "model"

// Aliases keep editor and export call sites unqualified while the pure timeline
// and project logic lives in the separately testable model package.
MIN_CLIP_SECONDS :: model.MIN_CLIP_SECONDS
PROJECT_VERSION :: model.PROJECT_VERSION

Timeline_Audio_Track :: model.Timeline_Audio_Track
Timeline_Source :: model.Timeline_Source
Timeline_Clip :: model.Timeline_Clip
Timeline :: model.Timeline
Project_Source :: model.Project_Source
Project_Clip :: model.Project_Clip
Project_File :: model.Project_File
Playback_Config :: model.Playback_Config
Playback_Clock :: model.Playback_Clock
Playback_Selection :: model.Playback_Selection
DEFAULT_PLAYBACK_CONFIG :: model.DEFAULT_PLAYBACK_CONFIG
playback_clock_step :: model.playback_clock_step
playback_select :: model.playback_select
playback_is_late :: model.playback_is_late
playback_is_rewind :: model.playback_is_rewind

clip_source_span :: model.clip_source_span
normalize_speed :: model.normalize_speed
clip_speed :: model.clip_speed
clip_duration :: model.clip_duration
timeline_duration :: model.timeline_duration
timeline_clip_start :: model.timeline_clip_start
timeline_at :: model.timeline_at
timeline_clip_end :: model.timeline_clip_end
timeline_add_source :: model.timeline_add_source
timeline_add_clip :: model.timeline_add_clip
timeline_clamp :: model.timeline_clamp
timeline_split :: model.timeline_split
timeline_delete :: model.timeline_delete
timeline_trim_start :: model.timeline_trim_start
timeline_trim_end :: model.timeline_trim_end
timeline_clear :: model.timeline_clear
timeline_copy :: model.timeline_copy
project_path_is_absolute :: model.project_path_is_absolute
project_resolve_source :: model.project_resolve_source
project_load_audio :: model.project_load_audio
project_save :: model.project_save
project_load :: model.project_load
