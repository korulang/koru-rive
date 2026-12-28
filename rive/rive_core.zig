// rive_core — comptime Rive wire-format decoder (extracted from rive/index.kz).
//
// Self-contained Zig: ".riv" bytes -> object graph. No Koru dependency; the
// ONLY thing a [transform] needs to `@import` to turn a .riv into a typed
// object list at compile time. The tables and helpers below are verbatim from
// rive/index.kz (oracle-checked); `decode` is decodeImpl with the runtime
// state (PtrLog/SmInputEvent/DepGraph) dropped and a caller allocator threaded
// through in place of the global `hotHeap`.
const std = @import("std");

const TypeKeyEntry = struct { key: u64, name: [:0]const u8 };
const PropEntry = struct { key: u16, field: i8, signed: bool = false, name: [:0]const u8 };

fn zsearch(comptime T: type, key: u64, items: []const T, keyOf: fn(T) u64) ?T {
    var lo: usize = 0;
    var hi: usize = items.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (keyOf(items[mid]) < key) lo = mid + 1 else hi = mid;
    }
    if (lo < items.len and keyOf(items[lo]) == key) return items[lo];
    return null;
}

const type_keys = [_]TypeKeyEntry{
    .{ .key = 1, .name = "Artboard" },
    .{ .key = 2, .name = "Node" },
    .{ .key = 3, .name = "Shape" },
    .{ .key = 4, .name = "Ellipse" },
    .{ .key = 5, .name = "StraightVertex" },
    .{ .key = 6, .name = "CubicDetachedVertex" },
    .{ .key = 7, .name = "Rectangle" },
    .{ .key = 8, .name = "Triangle" },
    .{ .key = 9, .name = "BindableProperty" },
    .{ .key = 10, .name = "Component" },
    .{ .key = 11, .name = "ContainerComponent" },
    .{ .key = 12, .name = "Path" },
    .{ .key = 13, .name = "Drawable" },
    .{ .key = 14, .name = "PathVertex" },
    .{ .key = 15, .name = "ParametricPath" },
    .{ .key = 16, .name = "PointsPath" },
    .{ .key = 17, .name = "RadialGradient" },
    .{ .key = 18, .name = "SolidColor" },
    .{ .key = 19, .name = "GradientStop" },
    .{ .key = 20, .name = "Fill" },
    .{ .key = 21, .name = "ShapePaint" },
    .{ .key = 22, .name = "LinearGradient" },
    .{ .key = 23, .name = "Backboard" },
    .{ .key = 24, .name = "Stroke" },
    .{ .key = 25, .name = "KeyedObject" },
    .{ .key = 26, .name = "KeyedProperty" },
    .{ .key = 27, .name = "Animation" },
    .{ .key = 28, .name = "CubicEaseInterpolator" },
    .{ .key = 29, .name = "KeyFrame" },
    .{ .key = 30, .name = "KeyFrameDouble" },
    .{ .key = 31, .name = "LinearAnimation" },
    .{ .key = 34, .name = "CubicAsymmetricVertex" },
    .{ .key = 35, .name = "CubicMirroredVertex" },
    .{ .key = 36, .name = "CubicVertex" },
    .{ .key = 37, .name = "KeyFrameColor" },
    .{ .key = 38, .name = "TransformComponent" },
    .{ .key = 39, .name = "SkeletalComponent" },
    .{ .key = 40, .name = "Bone" },
    .{ .key = 41, .name = "RootBone" },
    .{ .key = 42, .name = "ClippingShape" },
    .{ .key = 43, .name = "Skin" },
    .{ .key = 44, .name = "Tendon" },
    .{ .key = 45, .name = "Weight" },
    .{ .key = 46, .name = "CubicWeight" },
    .{ .key = 47, .name = "TrimPath" },
    .{ .key = 48, .name = "DrawTarget" },
    .{ .key = 49, .name = "DrawRules" },
    .{ .key = 50, .name = "KeyFrameId" },
    .{ .key = 51, .name = "Polygon" },
    .{ .key = 52, .name = "Star" },
    .{ .key = 53, .name = "StateMachine" },
    .{ .key = 54, .name = "StateMachineComponent" },
    .{ .key = 55, .name = "StateMachineInput" },
    .{ .key = 56, .name = "StateMachineNumber" },
    .{ .key = 57, .name = "StateMachineLayer" },
    .{ .key = 58, .name = "StateMachineTrigger" },
    .{ .key = 59, .name = "StateMachineBool" },
    .{ .key = 60, .name = "LayerState" },
    .{ .key = 61, .name = "AnimationState" },
    .{ .key = 62, .name = "AnyState" },
    .{ .key = 63, .name = "EntryState" },
    .{ .key = 64, .name = "ExitState" },
    .{ .key = 65, .name = "StateTransition" },
    .{ .key = 66, .name = "StateMachineLayerComponent" },
    .{ .key = 67, .name = "TransitionInputCondition" },
    .{ .key = 68, .name = "TransitionTriggerCondition" },
    .{ .key = 69, .name = "TransitionValueCondition" },
    .{ .key = 70, .name = "TransitionNumberCondition" },
    .{ .key = 71, .name = "TransitionBoolCondition" },
    .{ .key = 72, .name = "BlendState" },
    .{ .key = 73, .name = "BlendStateDirect" },
    .{ .key = 74, .name = "BlendAnimation" },
    .{ .key = 75, .name = "BlendAnimation1D" },
    .{ .key = 76, .name = "BlendState1DInput" },
    .{ .key = 77, .name = "BlendAnimationDirect" },
    .{ .key = 78, .name = "BlendStateTransition" },
    .{ .key = 79, .name = "Constraint" },
    .{ .key = 80, .name = "TargetedConstraint" },
    .{ .key = 81, .name = "IKConstraint" },
    .{ .key = 82, .name = "DistanceConstraint" },
    .{ .key = 83, .name = "TransformConstraint" },
    .{ .key = 84, .name = "KeyFrameBool" },
    .{ .key = 85, .name = "TransformComponentConstraint" },
    .{ .key = 86, .name = "TransformComponentConstraintY" },
    .{ .key = 87, .name = "TranslationConstraint" },
    .{ .key = 88, .name = "ScaleConstraint" },
    .{ .key = 89, .name = "RotationConstraint" },
    .{ .key = 90, .name = "TransformSpaceConstraint" },
    .{ .key = 91, .name = "WorldTransformComponent" },
    .{ .key = 92, .name = "NestedArtboard" },
    .{ .key = 93, .name = "NestedAnimation" },
    .{ .key = 95, .name = "NestedStateMachine" },
    .{ .key = 96, .name = "NestedSimpleAnimation" },
    .{ .key = 97, .name = "NestedLinearAnimation" },
    .{ .key = 98, .name = "NestedRemapAnimation" },
    .{ .key = 99, .name = "Asset" },
    .{ .key = 100, .name = "Image" },
    .{ .key = 103, .name = "FileAsset" },
    .{ .key = 104, .name = "DrawableAsset" },
    .{ .key = 105, .name = "ImageAsset" },
    .{ .key = 106, .name = "FileAssetContents" },
    .{ .key = 107, .name = "Vertex" },
    .{ .key = 108, .name = "MeshVertex" },
    .{ .key = 109, .name = "Mesh" },
    .{ .key = 110, .name = "ScriptedTransition" },
    .{ .key = 111, .name = "ContourMeshVertex" },
    .{ .key = 113, .name = "PaintImage" },
    .{ .key = 114, .name = "StateMachineListenerSingle" },
    .{ .key = 115, .name = "ListenerTriggerChange" },
    .{ .key = 116, .name = "ListenerInputChange" },
    .{ .key = 117, .name = "ListenerBoolChange" },
    .{ .key = 118, .name = "ListenerNumberChange" },
    .{ .key = 121, .name = "NestedInput" },
    .{ .key = 122, .name = "NestedTrigger" },
    .{ .key = 123, .name = "NestedBool" },
    .{ .key = 124, .name = "NestedNumber" },
    .{ .key = 125, .name = "ListenerAction" },
    .{ .key = 126, .name = "ListenerAlignTarget" },
    .{ .key = 127, .name = "CustomPropertyNumber" },
    .{ .key = 128, .name = "Event" },
    .{ .key = 129, .name = "CustomPropertyBoolean" },
    .{ .key = 130, .name = "CustomPropertyString" },
    .{ .key = 131, .name = "OpenUrlEvent" },
    .{ .key = 134, .name = "Text" },
    .{ .key = 135, .name = "TextValueRun" },
    .{ .key = 136, .name = "BitmapCache" },
    .{ .key = 137, .name = "TextStylePaint" },
    .{ .key = 138, .name = "CubicValueInterpolator" },
    .{ .key = 139, .name = "CubicInterpolator" },
    .{ .key = 141, .name = "FontAsset" },
    .{ .key = 142, .name = "KeyFrameString" },
    .{ .key = 144, .name = "TextStyleAxis" },
    .{ .key = 145, .name = "AdvanceableState" },
    .{ .key = 147, .name = "Solo" },
    .{ .key = 148, .name = "Joystick" },
    .{ .key = 153, .name = "SelectionStyle" },
    .{ .key = 154, .name = "LayerMask" },
    .{ .key = 155, .name = "ListenerInputTypePointerButton" },
    .{ .key = 156, .name = "StringTemplateArgument" },
    .{ .key = 157, .name = "StringTemplateArgumentString" },
    .{ .key = 158, .name = "TextModifierRange" },
    .{ .key = 159, .name = "TextModifierGroup" },
    .{ .key = 160, .name = "TextModifier" },
    .{ .key = 161, .name = "TextShapeModifier" },
    .{ .key = 162, .name = "TextVariationModifier" },
    .{ .key = 163, .name = "CubicInterpolatorComponent" },
    .{ .key = 164, .name = "TextStyleFeature" },
    .{ .key = 165, .name = "FollowPathConstraint" },
    .{ .key = 167, .name = "CustomProperty" },
    .{ .key = 168, .name = "ListenerFireEvent" },
    .{ .key = 169, .name = "StateMachineFireEvent" },
    .{ .key = 170, .name = "InterpolatingKeyFrame" },
    .{ .key = 171, .name = "KeyFrameCallback" },
    .{ .key = 174, .name = "ElasticInterpolator" },
    .{ .key = 175, .name = "KeyFrameInterpolator" },
    .{ .key = 176, .name = "StringTemplateArgumentNumber" },
    .{ .key = 177, .name = "DataConverterStringTemplate" },
    .{ .key = 406, .name = "AudioAsset" },
    .{ .key = 407, .name = "AudioEvent" },
    .{ .key = 409, .name = "LayoutComponent" },
    .{ .key = 420, .name = "LayoutComponentStyle" },
    .{ .key = 422, .name = "ExportAudio" },
    .{ .key = 426, .name = "ViewModelInstanceColor" },
    .{ .key = 427, .name = "ViewModelInstanceListItem" },
    .{ .key = 428, .name = "ViewModelInstanceValue" },
    .{ .key = 429, .name = "ViewModelComponent" },
    .{ .key = 430, .name = "ViewModelProperty" },
    .{ .key = 431, .name = "ViewModelPropertyNumber" },
    .{ .key = 432, .name = "ViewModelInstanceEnum" },
    .{ .key = 433, .name = "ViewModelInstanceString" },
    .{ .key = 434, .name = "ViewModelPropertyList" },
    .{ .key = 435, .name = "ViewModel" },
    .{ .key = 436, .name = "ViewModelPropertyViewModel" },
    .{ .key = 437, .name = "ViewModelInstance" },
    .{ .key = 438, .name = "DataEnumCustom" },
    .{ .key = 439, .name = "ViewModelPropertyEnumCustom" },
    .{ .key = 440, .name = "ViewModelPropertyColor" },
    .{ .key = 441, .name = "ViewModelInstanceList" },
    .{ .key = 442, .name = "ViewModelInstanceNumber" },
    .{ .key = 443, .name = "ViewModelPropertyString" },
    .{ .key = 444, .name = "ViewModelInstanceViewModel" },
    .{ .key = 445, .name = "DataEnumValue" },
    .{ .key = 446, .name = "DataBind" },
    .{ .key = 447, .name = "DataBindContext" },
    .{ .key = 448, .name = "ViewModelPropertyBoolean" },
    .{ .key = 449, .name = "ViewModelInstanceBoolean" },
    .{ .key = 450, .name = "KeyFrameUint" },
    .{ .key = 451, .name = "NestedArtboardLeaf" },
    .{ .key = 452, .name = "NestedArtboardLayout" },
    .{ .key = 471, .name = "BindablePropertyString" },
    .{ .key = 472, .name = "BindablePropertyBoolean" },
    .{ .key = 473, .name = "BindablePropertyNumber" },
    .{ .key = 474, .name = "BindablePropertyEnum" },
    .{ .key = 475, .name = "BindablePropertyColor" },
    .{ .key = 476, .name = "TransitionCondition" },
    .{ .key = 477, .name = "TransitionComparator" },
    .{ .key = 478, .name = "TransitionPropertyComparator" },
    .{ .key = 479, .name = "TransitionPropertyViewModelComparator" },
    .{ .key = 480, .name = "TransitionValueComparator" },
    .{ .key = 481, .name = "TransitionValueBooleanComparator" },
    .{ .key = 482, .name = "TransitionViewModelCondition" },
    .{ .key = 483, .name = "TransitionValueColorComparator" },
    .{ .key = 484, .name = "TransitionValueNumberComparator" },
    .{ .key = 485, .name = "TransitionValueEnumComparator" },
    .{ .key = 486, .name = "TransitionValueStringComparator" },
    .{ .key = 487, .name = "ListenerViewModelChange" },
    .{ .key = 488, .name = "DataConverter" },
    .{ .key = 489, .name = "DataConverterRounder" },
    .{ .key = 490, .name = "DataConverterToString" },
    .{ .key = 491, .name = "NSlicerTileMode" },
    .{ .key = 492, .name = "Axis" },
    .{ .key = 493, .name = "NSlicer" },
    .{ .key = 494, .name = "AxisY" },
    .{ .key = 495, .name = "AxisX" },
    .{ .key = 496, .name = "TransitionPropertyArtboardComparator" },
    .{ .key = 497, .name = "TransitionArtboardCondition" },
    .{ .key = 498, .name = "DataConverterGroupItem" },
    .{ .key = 499, .name = "DataConverterGroup" },
    .{ .key = 500, .name = "DataConverterOperationValue" },
    .{ .key = 501, .name = "ViewModelInstanceTrigger" },
    .{ .key = 502, .name = "ViewModelPropertyTrigger" },
    .{ .key = 503, .name = "BindablePropertyTrigger" },
    .{ .key = 504, .name = "DataConverterTrigger" },
    .{ .key = 505, .name = "TransitionValueTriggerComparator" },
    .{ .key = 506, .name = "DashPath" },
    .{ .key = 507, .name = "Dash" },
    .{ .key = 508, .name = "NSlicedNode" },
    .{ .key = 509, .name = "ViewModelPropertyEnum" },
    .{ .key = 510, .name = "DataEnum" },
    .{ .key = 511, .name = "ViewModelPropertyEnumSystem" },
    .{ .key = 512, .name = "DataEnumSystem" },
    .{ .key = 513, .name = "ForegroundLayoutDrawable" },
    .{ .key = 514, .name = "DataConverterSystemDegsToRads" },
    .{ .key = 515, .name = "DataConverterSystemNormalizer" },
    .{ .key = 516, .name = "DataConverterOperation" },
    .{ .key = 517, .name = "DataConverterOperationViewModel" },
    .{ .key = 519, .name = "DataConverterRangeMapper" },
    .{ .key = 520, .name = "DraggableConstraint" },
    .{ .key = 521, .name = "ScrollConstraint" },
    .{ .key = 522, .name = "ScrollBarConstraint" },
    .{ .key = 523, .name = "ScrollPhysics" },
    .{ .key = 524, .name = "ClampedScrollPhysics" },
    .{ .key = 525, .name = "ElasticScrollPhysics" },
    .{ .key = 527, .name = "BlendState1D" },
    .{ .key = 528, .name = "BlendState1DViewModel" },
    .{ .key = 529, .name = "ScriptAsset" },
    .{ .key = 530, .name = "DataConverterStringPad" },
    .{ .key = 531, .name = "DataConverterStringRemoveZeros" },
    .{ .key = 532, .name = "DataConverterStringTrim" },
    .{ .key = 533, .name = "Feather" },
    .{ .key = 534, .name = "DataConverterInterpolator" },
    .{ .key = 535, .name = "DataConverterBooleanNegate" },
    .{ .key = 536, .name = "DataConverterFormula" },
    .{ .key = 537, .name = "FormulaToken" },
    .{ .key = 538, .name = "FormulaTokenArgumentSeparator" },
    .{ .key = 539, .name = "FormulaTokenParenthesis" },
    .{ .key = 540, .name = "FormulaTokenParenthesisClose" },
    .{ .key = 541, .name = "FormulaTokenOperation" },
    .{ .key = 542, .name = "FormulaTokenFunction" },
    .{ .key = 543, .name = "FormulaTokenValue" },
    .{ .key = 544, .name = "FormulaTokenParenthesisOpen" },
    .{ .key = 545, .name = "FormulaTokenInput" },
    .{ .key = 546, .name = "TextTargetModifier" },
    .{ .key = 547, .name = "TextFollowPathModifier" },
    .{ .key = 548, .name = "CustomPropertyGroup" },
    .{ .key = 559, .name = "ArtboardComponentList" },
    .{ .key = 563, .name = "ViewModelPropertySymbol" },
    .{ .key = 564, .name = "ViewModelPropertySymbolListIndex" },
    .{ .key = 565, .name = "ViewModelInstanceSymbol" },
    .{ .key = 566, .name = "ViewModelInstanceSymbolListIndex" },
    .{ .key = 567, .name = "BindablePropertyInteger" },
    .{ .key = 568, .name = "DataConverterNumberToList" },
    .{ .key = 569, .name = "TextInput" },
    .{ .key = 570, .name = "TextInputDrawable" },
    .{ .key = 571, .name = "TextInputCursor" },
    .{ .key = 572, .name = "TextInputText" },
    .{ .key = 573, .name = "TextStyle" },
    .{ .key = 574, .name = "TextInputSelection" },
    .{ .key = 575, .name = "TextInputSelectedText" },
    .{ .key = 584, .name = "ViewModelPropertyAsset" },
    .{ .key = 585, .name = "ViewModelPropertyAssetImage" },
    .{ .key = 586, .name = "ViewModelInstanceAsset" },
    .{ .key = 587, .name = "ViewModelInstanceAssetImage" },
    .{ .key = 588, .name = "BindablePropertyAsset" },
    .{ .key = 590, .name = "BindablePropertyList" },
    .{ .key = 591, .name = "DataConverterListToLength" },
    .{ .key = 592, .name = "CustomPropertyColor" },
    .{ .key = 593, .name = "TransitionSelfComparator" },
    .{ .key = 596, .name = "BindablePropertyId" },
    .{ .key = 597, .name = "BindablePropertyArtboard" },
    .{ .key = 598, .name = "ViewModelPropertyArtboard" },
    .{ .key = 599, .name = "ViewModelInstanceArtboard" },
    .{ .key = 601, .name = "TransitionValueIdComparator" },
    .{ .key = 602, .name = "TransitionValueAssetComparator" },
    .{ .key = 603, .name = "ScriptedDrawable" },
    .{ .key = 606, .name = "ArtboardComponentListOverride" },
    .{ .key = 611, .name = "ScriptInputNumber" },
    .{ .key = 612, .name = "ScriptInputViewModelProperty" },
    .{ .key = 613, .name = "CustomPropertyTrigger" },
    .{ .key = 614, .name = "StateMachineFireTrigger" },
    .{ .key = 615, .name = "StateMachineFireAction" },
    .{ .key = 616, .name = "CustomPropertyEnum" },
    .{ .key = 617, .name = "DataConverterToNumber" },
    .{ .key = 618, .name = "ScriptInputTrigger" },
    .{ .key = 619, .name = "ListPath" },
    .{ .key = 620, .name = "PointsCommonPath" },
    .{ .key = 621, .name = "ScriptInputArtboard" },
    .{ .key = 625, .name = "ListFollowPathConstraint" },
    .{ .key = 626, .name = "ScriptInputColor" },
    .{ .key = 627, .name = "ScriptInputString" },
    .{ .key = 629, .name = "ScriptedDataConverter" },
    .{ .key = 630, .name = "TransitionValueArtboardComparator" },
    .{ .key = 631, .name = "ScriptInputBoolean" },
    .{ .key = 637, .name = "ScriptedLayout" },
    .{ .key = 640, .name = "ScriptedPathEffect" },
    .{ .key = 642, .name = "ManifestAsset" },
    .{ .key = 643, .name = "DataBindPath" },
    .{ .key = 644, .name = "TargetEffect" },
    .{ .key = 645, .name = "GroupEffect" },
    .{ .key = 646, .name = "ScriptedListenerAction" },
    .{ .key = 647, .name = "ScriptedTransitionCondition" },
    .{ .key = 648, .name = "ArtboardListMapRule" },
    .{ .key = 649, .name = "BlobAsset" },
    .{ .key = 652, .name = "FocusActionTarget" },
    .{ .key = 653, .name = "FocusData" },
    .{ .key = 654, .name = "StateMachineListener" },
    .{ .key = 658, .name = "ListenerInputType" },
    .{ .key = 659, .name = "ListenerInputTypeEvent" },
    .{ .key = 660, .name = "ListenerInputTypeViewModel" },
    .{ .key = 662, .name = "BindablePropertyViewModel" },
    .{ .key = 663, .name = "UserInput" },
    .{ .key = 664, .name = "KeyboardInput" },
    .{ .key = 665, .name = "ListenerInputTypeKeyboard" },
    .{ .key = 666, .name = "ListenerInputTypeText" },
    .{ .key = 667, .name = "TransitionPropertyComponentComparator" },
    .{ .key = 668, .name = "SemanticData" },
    .{ .key = 669, .name = "ListenerInputTypeSemantic" },
    .{ .key = 670, .name = "SemanticInput" },
    .{ .key = 671, .name = "FocusAction" },
    .{ .key = 672, .name = "FocusActionTraversal" },
    .{ .key = 970, .name = "ShaderAsset" },
    .{ .key = 971, .name = "TextAsset" },
    .{ .key = 972, .name = "ScriptedInterpolator" },
    .{ .key = 973, .name = "ListenerInputTypeGamepad" },
    .{ .key = 974, .name = "GamepadInput" },
    .{ .key = 1034, .name = "ViewModelPropertyAssetFont" },
    .{ .key = 1035, .name = "ViewModelInstanceAssetFont" },
    .{ .key = 1037, .name = "FocusActionClear" },
    .{ .key = 1038, .name = "TransitionFocusCondition" },
    .{ .key = 1039, .name = "ComponentOrigin" },
    .{ .key = 1043, .name = "ViewModelPropertyAssetBlob" },
    .{ .key = 1044, .name = "ViewModelInstanceAssetBlob" },
    .{ .key = 1056, .name = "LayoutSizingStyle" },
    .{ .key = 1057, .name = "LayoutNodeStyle" },
    .{ .key = 1058, .name = "GridTrack" },
    .{ .key = 1066, .name = "LayoutParticipant" },
    .{ .key = 1067, .name = "KeyFrameInt" },
    .{ .key = 1068, .name = "GridItemPlacement" },
    .{ .key = 1069, .name = "TextStyleBackground" },
    .{ .key = 1071, .name = "ScriptModuleAsset" },
    .{ .key = 1089, .name = "AngularGradient" },
    .{ .key = 1100, .name = "TextStyleReference" },
    .{ .key = 1101, .name = "TextStyleGlobal" },
};

const prop_entries = [_]PropEntry{
    .{ .key = 4, .field = 1, .name = "Component.name" },
    .{ .key = 5, .field = 0, .name = "Component.parentId" },
    .{ .key = 7, .field = 2, .name = "LayoutComponent.width" },
    .{ .key = 8, .field = 2, .name = "LayoutComponent.height" },
    .{ .key = 9, .field = 2, .name = "Node.xArtboard" },
    .{ .key = 10, .field = 2, .name = "Node.yArtboard" },
    .{ .key = 11, .field = 2, .name = "Artboard.originX" },
    .{ .key = 12, .field = 2, .name = "Artboard.originY" },
    .{ .key = 13, .field = 2, .name = "Node.x" },
    .{ .key = 14, .field = 2, .name = "Node.y" },
    .{ .key = 15, .field = 2, .name = "TransformComponent.rotation" },
    .{ .key = 16, .field = 2, .name = "TransformComponent.scaleX" },
    .{ .key = 17, .field = 2, .name = "TransformComponent.scaleY" },
    .{ .key = 18, .field = 2, .name = "WorldTransformComponent.opacity" },
    .{ .key = 20, .field = 2, .name = "ParametricPath.width" },
    .{ .key = 21, .field = 2, .name = "ParametricPath.height" },
    .{ .key = 23, .field = 0, .name = "Drawable.blendModeValue" },
    .{ .key = 24, .field = 2, .name = "Vertex.x" },
    .{ .key = 25, .field = 2, .name = "Vertex.y" },
    .{ .key = 26, .field = 2, .name = "StraightVertex.radius" },
    .{ .key = 31, .field = 2, .name = "Rectangle.cornerRadiusTL" },
    .{ .key = 32, .field = 4, .name = "PointsCommonPath.isClosed" },
    .{ .key = 33, .field = 2, .name = "LinearGradient.startY" },
    .{ .key = 34, .field = 2, .name = "LinearGradient.endX" },
    .{ .key = 35, .field = 2, .name = "LinearGradient.endY" },
    .{ .key = 37, .field = 3, .name = "SolidColor.colorValue" },
    .{ .key = 38, .field = 3, .name = "GradientStop.colorValue" },
    .{ .key = 39, .field = 2, .name = "GradientStop.position" },
    .{ .key = 40, .field = 0, .name = "Fill.fillRule" },
    .{ .key = 41, .field = 4, .name = "ShapePaint.isVisible" },
    .{ .key = 42, .field = 2, .name = "LinearGradient.startX" },
    .{ .key = 46, .field = 2, .name = "LinearGradient.opacity" },
    .{ .key = 47, .field = 2, .name = "Stroke.thickness" },
    .{ .key = 48, .field = 0, .name = "Stroke.cap" },
    .{ .key = 49, .field = 0, .name = "Stroke.join" },
    .{ .key = 50, .field = 4, .name = "Stroke.transformAffectsStroke" },
    .{ .key = 51, .field = 0, .name = "KeyedObject.objectId" },
    .{ .key = 53, .field = 0, .name = "KeyedProperty.propertyKey" },
    .{ .key = 55, .field = 1, .name = "Animation.name" },
    .{ .key = 56, .field = 0, .name = "LinearAnimation.fps" },
    .{ .key = 57, .field = 0, .name = "LinearAnimation.duration" },
    .{ .key = 58, .field = 2, .name = "LinearAnimation.speed" },
    .{ .key = 59, .field = 0, .name = "LinearAnimation.loopValue" },
    .{ .key = 60, .field = 0, .name = "LinearAnimation.workStart" },
    .{ .key = 61, .field = 0, .name = "LinearAnimation.workEnd" },
    .{ .key = 62, .field = 4, .name = "LinearAnimation.enableWorkArea" },
    .{ .key = 63, .field = 2, .name = "CubicInterpolator.x1" },
    .{ .key = 64, .field = 2, .name = "CubicInterpolator.y1" },
    .{ .key = 65, .field = 2, .name = "CubicInterpolator.x2" },
    .{ .key = 66, .field = 2, .name = "CubicInterpolator.y2" },
    .{ .key = 67, .field = 0, .name = "KeyFrame.frame" },
    .{ .key = 68, .field = 0, .name = "InterpolatingKeyFrame.interpolationType" },
    .{ .key = 69, .field = 0, .name = "InterpolatingKeyFrame.interpolatorId" },
    .{ .key = 70, .field = 2, .name = "KeyFrameDouble.value" },
    .{ .key = 79, .field = 2, .name = "CubicAsymmetricVertex.rotation" },
    .{ .key = 80, .field = 2, .name = "CubicAsymmetricVertex.inDistance" },
    .{ .key = 81, .field = 2, .name = "CubicAsymmetricVertex.outDistance" },
    .{ .key = 82, .field = 2, .name = "CubicMirroredVertex.rotation" },
    .{ .key = 83, .field = 2, .name = "CubicMirroredVertex.distance" },
    .{ .key = 84, .field = 2, .name = "CubicDetachedVertex.inRotation" },
    .{ .key = 85, .field = 2, .name = "CubicDetachedVertex.inDistance" },
    .{ .key = 86, .field = 2, .name = "CubicDetachedVertex.outRotation" },
    .{ .key = 87, .field = 2, .name = "CubicDetachedVertex.outDistance" },
    .{ .key = 88, .field = 3, .name = "KeyFrameColor.value" },
    .{ .key = 89, .field = 2, .name = "Bone.length" },
    .{ .key = 90, .field = 2, .name = "RootBone.x" },
    .{ .key = 91, .field = 2, .name = "RootBone.y" },
    .{ .key = 92, .field = 0, .name = "ClippingShape.sourceId" },
    .{ .key = 93, .field = 0, .name = "ClippingShape.fillRule" },
    .{ .key = 94, .field = 4, .name = "ClippingShape.isVisible" },
    .{ .key = 95, .field = 0, .name = "Tendon.boneId" },
    .{ .key = 96, .field = 2, .name = "Tendon.xx" },
    .{ .key = 97, .field = 2, .name = "Tendon.yx" },
    .{ .key = 98, .field = 2, .name = "Tendon.xy" },
    .{ .key = 99, .field = 2, .name = "Tendon.yy" },
    .{ .key = 100, .field = 2, .name = "Tendon.tx" },
    .{ .key = 101, .field = 2, .name = "Tendon.ty" },
    .{ .key = 102, .field = 0, .name = "Weight.values" },
    .{ .key = 103, .field = 0, .name = "Weight.indices" },
    .{ .key = 104, .field = 2, .name = "Skin.xx" },
    .{ .key = 105, .field = 2, .name = "Skin.yx" },
    .{ .key = 106, .field = 2, .name = "Skin.xy" },
    .{ .key = 107, .field = 2, .name = "Skin.yy" },
    .{ .key = 108, .field = 2, .name = "Skin.tx" },
    .{ .key = 109, .field = 2, .name = "Skin.ty" },
    .{ .key = 110, .field = 0, .name = "CubicWeight.inValues" },
    .{ .key = 111, .field = 0, .name = "CubicWeight.inIndices" },
    .{ .key = 112, .field = 0, .name = "CubicWeight.outValues" },
    .{ .key = 113, .field = 0, .name = "CubicWeight.outIndices" },
    .{ .key = 114, .field = 2, .name = "TrimPath.start" },
    .{ .key = 115, .field = 2, .name = "TrimPath.end" },
    .{ .key = 116, .field = 2, .name = "TrimPath.offset" },
    .{ .key = 117, .field = 0, .name = "TrimPath.modeValue" },
    .{ .key = 118, .field = 0, .name = "ColorChannels.colorRed" },
    .{ .key = 119, .field = 0, .name = "DrawTarget.drawableId" },
    .{ .key = 120, .field = 0, .name = "DrawTarget.placementValue" },
    .{ .key = 121, .field = 0, .name = "DrawRules.drawTargetId" },
    .{ .key = 122, .field = 0, .name = "KeyFrameId.value" },
    .{ .key = 123, .field = 2, .name = "ParametricPath.originX" },
    .{ .key = 124, .field = 2, .name = "ParametricPath.originY" },
    .{ .key = 125, .field = 0, .name = "Polygon.points" },
    .{ .key = 126, .field = 2, .name = "Polygon.cornerRadius" },
    .{ .key = 127, .field = 2, .name = "Star.innerRadius" },
    .{ .key = 128, .field = 0, .name = "Path.pathFlags" },
    .{ .key = 129, .field = 0, .name = "Drawable.drawableFlags" },
    .{ .key = 136, .field = 0, .name = "ColorChannels.colorGreen" },
    .{ .key = 138, .field = 1, .name = "StateMachineComponent.name" },
    .{ .key = 140, .field = 2, .name = "StateMachineNumber.value" },
    .{ .key = 141, .field = 4, .name = "StateMachineBool.value" },
    .{ .key = 149, .field = 0, .name = "AnimationState.animationId" },
    .{ .key = 151, .field = 0, .name = "StateTransition.stateToId" },
    .{ .key = 152, .field = 0, .name = "StateTransition.flags" },
    .{ .key = 155, .field = 0, .name = "TransitionInputCondition.inputId" },
    .{ .key = 156, .field = 0, .name = "TransitionValueCondition.opValue" },
    .{ .key = 157, .field = 2, .name = "TransitionNumberCondition.value" },
    .{ .key = 158, .field = 0, .name = "StateTransition.duration" },
    .{ .key = 160, .field = 0, .name = "StateTransition.exitTime" },
    .{ .key = 161, .field = 2, .name = "Rectangle.cornerRadiusTR" },
    .{ .key = 162, .field = 2, .name = "Rectangle.cornerRadiusBL" },
    .{ .key = 163, .field = 2, .name = "Rectangle.cornerRadiusBR" },
    .{ .key = 164, .field = 4, .name = "Rectangle.linkCornerRadius" },
    .{ .key = 165, .field = 0, .name = "BlendAnimation.animationId" },
    .{ .key = 166, .field = 2, .name = "BlendAnimation1D.value" },
    .{ .key = 167, .field = 0, .name = "BlendState1DInput.inputId" },
    .{ .key = 168, .field = 0, .name = "BlendAnimationDirect.inputId" },
    .{ .key = 171, .field = 0, .name = "BlendStateTransition.exitBlendAnimationId" },
    .{ .key = 172, .field = 2, .name = "Constraint.strength" },
    .{ .key = 173, .field = 0, .name = "TargetedConstraint.targetId" },
    .{ .key = 174, .field = 4, .name = "IKConstraint.invertDirection" },
    .{ .key = 175, .field = 0, .name = "IKConstraint.parentBoneCount" },
    .{ .key = 177, .field = 2, .name = "DistanceConstraint.distance" },
    .{ .key = 178, .field = 0, .name = "DistanceConstraint.modeValue" },
    .{ .key = 179, .field = 0, .name = "TransformSpaceConstraint.sourceSpaceValue" },
    .{ .key = 180, .field = 0, .name = "TransformSpaceConstraint.destSpaceValue" },
    .{ .key = 181, .field = 4, .name = "KeyFrameBool.value" },
    .{ .key = 182, .field = 2, .name = "TransformComponentConstraint.copyFactor" },
    .{ .key = 183, .field = 2, .name = "TransformComponentConstraint.minValue" },
    .{ .key = 184, .field = 2, .name = "TransformComponentConstraint.maxValue" },
    .{ .key = 185, .field = 2, .name = "TransformComponentConstraintY.copyFactorY" },
    .{ .key = 186, .field = 2, .name = "TransformComponentConstraintY.minValueY" },
    .{ .key = 187, .field = 2, .name = "TransformComponentConstraintY.maxValueY" },
    .{ .key = 188, .field = 4, .name = "TransformComponentConstraint.offset" },
    .{ .key = 189, .field = 4, .name = "TransformComponentConstraint.doesCopy" },
    .{ .key = 190, .field = 4, .name = "TransformComponentConstraint.min" },
    .{ .key = 191, .field = 4, .name = "TransformComponentConstraint.max" },
    .{ .key = 192, .field = 4, .name = "TransformComponentConstraintY.doesCopyY" },
    .{ .key = 193, .field = 4, .name = "TransformComponentConstraintY.minY" },
    .{ .key = 194, .field = 4, .name = "TransformComponentConstraintY.maxY" },
    .{ .key = 195, .field = 0, .name = "TransformComponentConstraint.minMaxSpaceValue" },
    .{ .key = 196, .field = 4, .name = "LayoutComponent.clip" },
    .{ .key = 197, .field = 0, .name = "NestedArtboard.artboardId" },
    .{ .key = 198, .field = 0, .name = "NestedAnimation.animationId" },
    .{ .key = 199, .field = 2, .name = "NestedSimpleAnimation.speed" },
    .{ .key = 200, .field = 2, .name = "NestedLinearAnimation.mix" },
    .{ .key = 201, .field = 4, .name = "NestedSimpleAnimation.isPlaying" },
    .{ .key = 202, .field = 2, .name = "NestedRemapAnimation.time" },
    .{ .key = 203, .field = 1, .name = "Asset.name" },
    .{ .key = 204, .field = 0, .name = "FileAsset.assetId" },
    .{ .key = 206, .field = 0, .name = "Image.assetId" },
    .{ .key = 207, .field = 2, .name = "DrawableAsset.height" },
    .{ .key = 208, .field = 2, .name = "DrawableAsset.width" },
    .{ .key = 210, .field = 0, .name = "ColorChannels.colorBlue" },
    .{ .key = 212, .field = 1, .name = "FileAssetContents.bytes" },
    .{ .key = 215, .field = 2, .name = "MeshVertex.u" },
    .{ .key = 216, .field = 2, .name = "MeshVertex.v" },
    .{ .key = 218, .field = 0, .name = "ColorChannels.colorAlpha" },
    .{ .key = 221, .field = 0, .name = "ScrollConstraint.virtualizeBuffer" },
    .{ .key = 222, .field = 0, .name = "TextInput.alignValue" },
    .{ .key = 223, .field = 1, .name = "Mesh.triangleIndexBytes" },
    .{ .key = 224, .field = 0, .name = "StateMachineListener.targetId" },
    .{ .key = 225, .field = 0, .name = "StateMachineListenerSingle.listenerTypeValue" },
    .{ .key = 227, .field = 0, .name = "ListenerInputChange.inputId" },
    .{ .key = 228, .field = 0, .name = "ListenerBoolChange.value" },
    .{ .key = 229, .field = 2, .name = "ListenerNumberChange.value" },
    .{ .key = 236, .field = 0, .name = "Artboard.defaultStateMachineId" },
    .{ .key = 237, .field = 0, .name = "NestedInput.inputId" },
    .{ .key = 238, .field = 4, .name = "NestedBool.nestedValue" },
    .{ .key = 239, .field = 2, .name = "NestedNumber.nestedValue" },
    .{ .key = 240, .field = 0, .name = "ListenerAlignTarget.targetId" },
    .{ .key = 243, .field = 2, .name = "CustomPropertyNumber.propertyValue" },
    .{ .key = 245, .field = 4, .name = "CustomPropertyBoolean.propertyValue" },
    .{ .key = 246, .field = 1, .name = "CustomPropertyString.propertyValue" },
    .{ .key = 248, .field = 1, .name = "OpenUrlEvent.url" },
    .{ .key = 249, .field = 0, .name = "OpenUrlEvent.targetValue" },
    .{ .key = 268, .field = 1, .name = "TextValueRun.text" },
    .{ .key = 269, .field = 0, .name = "PaintImage.imageSamplerFilter" },
    .{ .key = 270, .field = 0, .name = "PaintImage.imageSamplerWrapX" },
    .{ .key = 271, .field = 0, .name = "PaintImage.imageSamplerWrapY" },
    .{ .key = 272, .field = 0, .name = "TextValueRun.styleId" },
    .{ .key = 273, .field = 0, .name = "ScriptedTransition.activeComponentId" },
    .{ .key = 274, .field = 2, .name = "TextStyle.fontSize" },
    .{ .key = 279, .field = 0, .name = "TextStyle.fontAssetId" },
    .{ .key = 280, .field = 1, .name = "KeyFrameString.value" },
    .{ .key = 281, .field = 0, .name = "Text.alignValue" },
    .{ .key = 284, .field = 0, .name = "Text.sizingValue" },
    .{ .key = 285, .field = 2, .name = "Text.width" },
    .{ .key = 286, .field = 2, .name = "Text.height" },
    .{ .key = 287, .field = 0, .name = "Text.overflowValue" },
    .{ .key = 288, .field = 2, .name = "TextStyleAxis.axisValue" },
    .{ .key = 289, .field = 0, .name = "TextStyleAxis.tag" },
    .{ .key = 292, .field = 2, .name = "AdvanceableState.speed" },
    .{ .key = 296, .field = 0, .name = "Solo.activeComponentId" },
    .{ .key = 297, .field = 2, .name = "BlendAnimationDirect.mixValue" },
    .{ .key = 298, .field = 0, .name = "BlendAnimationDirect.blendSource" },
    .{ .key = 299, .field = 2, .name = "Joystick.x" },
    .{ .key = 300, .field = 2, .name = "Joystick.y" },
    .{ .key = 301, .field = 0, .name = "Joystick.xId" },
    .{ .key = 302, .field = 0, .name = "Joystick.yId" },
    .{ .key = 303, .field = 2, .name = "Joystick.posX" },
    .{ .key = 304, .field = 2, .name = "Joystick.posY" },
    .{ .key = 305, .field = 2, .name = "Joystick.width" },
    .{ .key = 306, .field = 2, .name = "Joystick.height" },
    .{ .key = 307, .field = 2, .name = "Joystick.originX" },
    .{ .key = 308, .field = 2, .name = "Joystick.originY" },
    .{ .key = 312, .field = 0, .name = "Joystick.joystickFlags" },
    .{ .key = 313, .field = 0, .name = "Joystick.handleSourceId" },
    .{ .key = 315, .field = 4, .name = "Text.fitFontSizeResizesBox" },
    .{ .key = 316, .field = 0, .name = "TextModifierRange.unitsValue" },
    .{ .key = 317, .field = 2, .name = "TextModifierRange.falloffFrom" },
    .{ .key = 318, .field = 2, .name = "TextModifierRange.falloffTo" },
    .{ .key = 319, .field = 2, .name = "TextModifierRange.offset" },
    .{ .key = 320, .field = 0, .name = "TextVariationModifier.axisTag" },
    .{ .key = 321, .field = 2, .name = "TextVariationModifier.axisValue" },
    .{ .key = 322, .field = 2, .name = "TextModifierGroup.x" },
    .{ .key = 323, .field = 2, .name = "TextModifierGroup.y" },
    .{ .key = 324, .field = 2, .name = "TextModifierGroup.opacity" },
    .{ .key = 325, .field = 0, .name = "TextModifierRange.typeValue" },
    .{ .key = 326, .field = 0, .name = "TextModifierRange.modeValue" },
    .{ .key = 327, .field = 2, .name = "TextModifierRange.modifyFrom" },
    .{ .key = 328, .field = 2, .name = "TextModifierGroup.originX" },
    .{ .key = 329, .field = 2, .name = "TextModifierGroup.originY" },
    .{ .key = 330, .field = 2, .name = "TextModifierGroup.scaleX" },
    .{ .key = 331, .field = 2, .name = "TextModifierGroup.scaleY" },
    .{ .key = 332, .field = 2, .name = "TextModifierGroup.rotation" },
    .{ .key = 333, .field = 4, .name = "TextModifierRange.clamp" },
    .{ .key = 334, .field = 2, .name = "TextModifierRange.strength" },
    .{ .key = 335, .field = 0, .name = "TextModifierGroup.modifierFlags" },
    .{ .key = 336, .field = 2, .name = "TextModifierRange.modifyTo" },
    .{ .key = 337, .field = 2, .name = "CubicInterpolatorComponent.x1" },
    .{ .key = 338, .field = 2, .name = "CubicInterpolatorComponent.y1" },
    .{ .key = 339, .field = 2, .name = "CubicInterpolatorComponent.x2" },
    .{ .key = 340, .field = 2, .name = "CubicInterpolatorComponent.y2" },
    .{ .key = 349, .field = 0, .name = "StateTransition.interpolationType" },
    .{ .key = 350, .field = 0, .name = "StateTransition.interpolatorId" },
    .{ .key = 356, .field = 0, .name = "TextStyleFeature.tag" },
    .{ .key = 357, .field = 0, .name = "TextStyleFeature.featureValue" },
    .{ .key = 359, .field = 1, .name = "FileAsset.cdnUuid" },
    .{ .key = 362, .field = 1, .name = "FileAsset.cdnBaseUrl" },
    .{ .key = 363, .field = 2, .name = "FollowPathConstraint.distance" },
    .{ .key = 364, .field = 4, .name = "FollowPathConstraint.orient" },
    .{ .key = 365, .field = 4, .name = "FollowPathConstraint.offset" },
    .{ .key = 366, .field = 2, .name = "Text.originX" },
    .{ .key = 367, .field = 2, .name = "Text.originY" },
    .{ .key = 368, .field = 2, .name = "PaintImage.imageScaleY" },
    .{ .key = 369, .field = 2, .name = "PaintImage.imageOffsetX" },
    .{ .key = 370, .field = 2, .name = "TextStyle.lineHeight" },
    .{ .key = 371, .field = 2, .name = "Text.paragraphSpacing" },
    .{ .key = 372, .field = 2, .name = "TransformConstraint.originX" },
    .{ .key = 373, .field = 2, .name = "TransformConstraint.originY" },
    .{ .key = 376, .field = 4, .name = "LinearAnimation.quantize" },
    .{ .key = 377, .field = 0, .name = "Text.originValue" },
    .{ .key = 378, .field = 0, .name = "TextModifierRange.runId" },
    .{ .key = 380, .field = 2, .name = "Image.originX" },
    .{ .key = 381, .field = 2, .name = "Image.originY" },
    .{ .key = 389, .field = 0, .name = "ListenerFireEvent.eventId" },
    .{ .key = 390, .field = 2, .name = "TextStyle.letterSpacing" },
    .{ .key = 392, .field = 0, .name = "StateMachineFireEvent.eventId" },
    .{ .key = 393, .field = 0, .name = "StateMachineFireAction.occursValue" },
    .{ .key = 399, .field = 0, .name = "StateMachineListenerSingle.eventId" },
    .{ .key = 400, .field = 0, .name = "ListenerInputChange.nestedInputId" },
    .{ .key = 405, .field = 0, .name = "ElasticInterpolator.easingValue" },
    .{ .key = 406, .field = 2, .name = "ElasticInterpolator.amplitude" },
    .{ .key = 407, .field = 2, .name = "ElasticInterpolator.period" },
    .{ .key = 408, .field = 0, .name = "AudioEvent.assetId" },
    .{ .key = 410, .field = 2, .name = "PaintImage.imageOffsetY" },
    .{ .key = 411, .field = 2, .name = "PaintImage.imageRotation" },
    .{ .key = 412, .field = 0, .name = "PaintImage.imageSizeMode" },
    .{ .key = 414, .field = 0, .name = "ScriptedTransition.listSource" },
    .{ .key = 415, .field = 0, .name = "PaintImage.imageAssetId" },
    .{ .key = 416, .field = 2, .name = "PaintImage.imageScaleX" },
    .{ .key = 417, .field = 2, .name = "BitmapCache.resolution" },
    .{ .key = 418, .field = 0, .name = "BitmapCache.cacheFlags" },
    .{ .key = 419, .field = 4, .name = "BitmapCache.cacheEnabled" },
    .{ .key = 420, .field = 4, .name = "BitmapCache.dither" },
    .{ .key = 446, .field = 0, .name = "Text.wordBreakValue" },
    .{ .key = 447, .field = 3, .name = "SelectionStyle.highlightColor" },
    .{ .key = 448, .field = 2, .name = "SelectionStyle.cornerRadius" },
    .{ .key = 449, .field = 0, .name = "CustomProperty.nameId" },
    .{ .key = 450, .field = 0, .name = "Drawable.additiveAmount" },
    .{ .key = 451, .field = 4, .name = "LayoutSizingStyle.hugUnbounded" },
    .{ .key = 452, .field = 0, .name = "ShapePaint.additiveAmount" },
    .{ .key = 453, .field = 0, .name = "ListenerViewModelChange.inputValue" },
    .{ .key = 454, .field = 0, .name = "ListenerViewModelChange.inputValueIndex" },
    .{ .key = 455, .field = 0, .name = "LayerMask.maskModeValue" },
    .{ .key = 456, .field = 4, .name = "LayerMask.isVisible" },
    .{ .key = 457, .field = 4, .name = "LayerMask.sourceDraws" },
    .{ .key = 458, .field = 2, .name = "LayerMask.resolution" },
    .{ .key = 459, .field = 0, .name = "LayerMask.sourceId" },
    .{ .key = 460, .field = 0, .name = "LayerMask.maskFlags" },
    .{ .key = 461, .field = 4, .name = "LayerMask.useCustomBounds" },
    .{ .key = 462, .field = 2, .name = "LayerMask.boundsX" },
    .{ .key = 463, .field = 2, .name = "LayerMask.boundsY" },
    .{ .key = 464, .field = 2, .name = "LayerMask.boundsWidth" },
    .{ .key = 465, .field = 2, .name = "LayerMask.boundsHeight" },
    .{ .key = 466, .field = 0, .name = "ScrollConstraint.scrollFlags" },
    .{ .key = 467, .field = 4, .name = "ScrollConstraint.wheelInteractive" },
    .{ .key = 468, .field = 0, .name = "ListenerInputTypePointerButton.pointerButtonValue" },
    .{ .key = 470, .field = 0, .name = "Stroke.position" },
    .{ .key = 481, .field = 1, .name = "StringTemplateArgument.name" },
    .{ .key = 482, .field = 1, .name = "StringTemplateArgumentString.propertyValue" },
    .{ .key = 483, .field = 2, .name = "StringTemplateArgumentNumber.propertyValue" },
    .{ .key = 485, .field = 1, .name = "DataConverterStringTemplate.openDelimiter" },
    .{ .key = 486, .field = 1, .name = "DataConverterStringTemplate.closeDelimiter" },
    .{ .key = 487, .field = 0, .name = "PaintImage.artboardId" },
    .{ .key = 489, .field = 0, .name = "TextInput.maxCharacters" },
    .{ .key = 490, .field = 0, .name = "TextInput.maxLines" },
    .{ .key = 493, .field = 0, .name = "TextStyleGlobal.artboardId" },
    .{ .key = 494, .field = 0, .name = "LayoutComponent.styleId" },
    .{ .key = 498, .field = 2, .name = "LayoutComponentStyle.gapHorizontal" },
    .{ .key = 499, .field = 2, .name = "LayoutComponentStyle.gapVertical" },
    .{ .key = 500, .field = 2, .name = "LayoutSizingStyle.maxWidth" },
    .{ .key = 501, .field = 2, .name = "LayoutSizingStyle.maxHeight" },
    .{ .key = 502, .field = 2, .name = "LayoutSizingStyle.minWidth" },
    .{ .key = 503, .field = 2, .name = "LayoutSizingStyle.minHeight" },
    .{ .key = 504, .field = 2, .name = "LayoutComponentStyle.borderLeft" },
    .{ .key = 505, .field = 2, .name = "LayoutComponentStyle.borderRight" },
    .{ .key = 506, .field = 2, .name = "LayoutComponentStyle.borderTop" },
    .{ .key = 507, .field = 2, .name = "LayoutComponentStyle.borderBottom" },
    .{ .key = 508, .field = 2, .name = "LayoutComponentStyle.marginLeft" },
    .{ .key = 509, .field = 2, .name = "LayoutComponentStyle.marginRight" },
    .{ .key = 510, .field = 2, .name = "LayoutComponentStyle.marginTop" },
    .{ .key = 511, .field = 2, .name = "LayoutComponentStyle.marginBottom" },
    .{ .key = 512, .field = 2, .name = "LayoutComponentStyle.paddingLeft" },
    .{ .key = 513, .field = 2, .name = "LayoutComponentStyle.paddingRight" },
    .{ .key = 514, .field = 2, .name = "LayoutComponentStyle.paddingTop" },
    .{ .key = 515, .field = 2, .name = "LayoutComponentStyle.paddingBottom" },
    .{ .key = 516, .field = 2, .name = "LayoutComponentStyle.positionLeft" },
    .{ .key = 517, .field = 2, .name = "LayoutComponentStyle.positionRight" },
    .{ .key = 518, .field = 2, .name = "LayoutComponentStyle.positionTop" },
    .{ .key = 519, .field = 2, .name = "LayoutComponentStyle.positionBottom" },
    .{ .key = 523, .field = 2, .name = "LayoutComponentStyle.flexBasis" },
    .{ .key = 524, .field = 2, .name = "LayoutComponentStyle.aspectRatio" },
    .{ .key = 530, .field = 2, .name = "ExportAudio.volume" },
    .{ .key = 535, .field = 0, .name = "StateMachineListener.phaseValue" },
    .{ .key = 536, .field = 0, .name = "LayerState.flags" },
    .{ .key = 537, .field = 0, .name = "StateTransition.randomWeight" },
    .{ .key = 538, .field = 0, .name = "NestedArtboardLeaf.fit" },
    .{ .key = 541, .field = 4, .name = "ListenerAlignTarget.preserveOffset" },
    .{ .key = 546, .field = 0, .name = "LayoutComponentStyle.aspectRatioAxisValue" },
    .{ .key = 549, .field = 0, .name = "ViewModelInstanceListItem.viewModelId" },
    .{ .key = 550, .field = 0, .name = "ViewModelInstanceListItem.viewModelInstanceId" },
    .{ .key = 554, .field = 0, .name = "ViewModelInstanceValue.viewModelPropertyId" },
    .{ .key = 555, .field = 3, .name = "ViewModelInstanceColor.propertyValue" },
    .{ .key = 557, .field = 1, .name = "ViewModelComponent.name" },
    .{ .key = 560, .field = 0, .name = "ViewModelInstanceEnum.propertyValue" },
    .{ .key = 561, .field = 1, .name = "ViewModelInstanceString.propertyValue" },
    .{ .key = 565, .field = 0, .name = "ViewModelPropertyViewModel.viewModelReferenceId" },
    .{ .key = 566, .field = 0, .name = "ViewModelInstance.viewModelId" },
    .{ .key = 572, .field = 1, .name = "DataEnumCustom.name" },
    .{ .key = 574, .field = 0, .name = "ViewModelPropertyEnumCustom.enumId" },
    .{ .key = 575, .field = 2, .name = "ViewModelInstanceNumber.propertyValue" },
    .{ .key = 577, .field = 0, .name = "ViewModelInstanceViewModel.propertyValue" },
    .{ .key = 578, .field = 1, .name = "DataEnumValue.key" },
    .{ .key = 579, .field = 1, .name = "DataEnumValue.value" },
    .{ .key = 582, .field = 1, .name = "NestedArtboard.dataBindPathIds" },
    .{ .key = 583, .field = 0, .name = "Artboard.viewModelId" },
    .{ .key = 586, .field = 0, .name = "DataBind.propertyKey" },
    .{ .key = 587, .field = 0, .name = "DataBind.flags" },
    .{ .key = 588, .field = 1, .name = "DataBindContext.sourcePathIds" },
    .{ .key = 589, .field = 0, .name = "LayoutComponentStyle.animationStyleType" },
    .{ .key = 590, .field = 0, .name = "LayoutComponentStyle.interpolationType" },
    .{ .key = 591, .field = 0, .name = "LayoutComponentStyle.interpolatorId" },
    .{ .key = 592, .field = 2, .name = "LayoutComponentStyle.interpolationTime" },
    .{ .key = 593, .field = 4, .name = "ViewModelInstanceBoolean.propertyValue" },
    .{ .key = 596, .field = 0, .name = "LayoutSizingStyle.displayValue" },
    .{ .key = 597, .field = 0, .name = "LayoutComponentStyle.positionTypeValue" },
    .{ .key = 598, .field = 0, .name = "LayoutComponentStyle.flexDirectionValue" },
    .{ .key = 599, .field = 0, .name = "LayoutComponentStyle.directionValue" },
    .{ .key = 604, .field = 0, .name = "LayoutComponentStyle.flexWrapValue" },
    .{ .key = 605, .field = 0, .name = "LayoutComponentStyle.overflowValue" },
    .{ .key = 606, .field = 4, .name = "LayoutComponentStyle.intrinsicallySizedValue" },
    .{ .key = 607, .field = 0, .name = "LayoutSizingStyle.widthUnitsValue" },
    .{ .key = 608, .field = 0, .name = "LayoutSizingStyle.heightUnitsValue" },
    .{ .key = 609, .field = 0, .name = "LayoutComponentStyle.borderLeftUnitsValue" },
    .{ .key = 610, .field = 0, .name = "LayoutComponentStyle.borderRightUnitsValue" },
    .{ .key = 611, .field = 0, .name = "LayoutComponentStyle.borderTopUnitsValue" },
    .{ .key = 612, .field = 0, .name = "LayoutComponentStyle.borderBottomUnitsValue" },
    .{ .key = 613, .field = 0, .name = "LayoutComponentStyle.marginLeftUnitsValue" },
    .{ .key = 614, .field = 0, .name = "LayoutComponentStyle.marginRightUnitsValue" },
    .{ .key = 615, .field = 0, .name = "LayoutComponentStyle.marginTopUnitsValue" },
    .{ .key = 616, .field = 0, .name = "LayoutComponentStyle.marginBottomUnitsValue" },
    .{ .key = 617, .field = 0, .name = "LayoutComponentStyle.paddingLeftUnitsValue" },
    .{ .key = 618, .field = 0, .name = "LayoutComponentStyle.paddingRightUnitsValue" },
    .{ .key = 619, .field = 0, .name = "LayoutComponentStyle.paddingTopUnitsValue" },
    .{ .key = 620, .field = 0, .name = "LayoutComponentStyle.paddingBottomUnitsValue" },
    .{ .key = 621, .field = 0, .name = "LayoutComponentStyle.positionLeftUnitsValue" },
    .{ .key = 622, .field = 0, .name = "LayoutComponentStyle.positionRightUnitsValue" },
    .{ .key = 623, .field = 0, .name = "LayoutComponentStyle.positionTopUnitsValue" },
    .{ .key = 624, .field = 0, .name = "LayoutComponentStyle.positionBottomUnitsValue" },
    .{ .key = 625, .field = 0, .name = "LayoutComponentStyle.gapHorizontalUnitsValue" },
    .{ .key = 626, .field = 0, .name = "LayoutComponentStyle.gapVerticalUnitsValue" },
    .{ .key = 627, .field = 0, .name = "LayoutSizingStyle.minWidthUnitsValue" },
    .{ .key = 628, .field = 0, .name = "LayoutSizingStyle.minHeightUnitsValue" },
    .{ .key = 629, .field = 0, .name = "LayoutSizingStyle.maxWidthUnitsValue" },
    .{ .key = 630, .field = 0, .name = "LayoutSizingStyle.maxHeightUnitsValue" },
    .{ .key = 631, .field = 0, .name = "KeyFrameUint.value" },
    .{ .key = 632, .field = 0, .name = "LayoutComponentStyle.layoutAlignmentType" },
    .{ .key = 634, .field = 4, .name = "BindablePropertyBoolean.propertyValue" },
    .{ .key = 635, .field = 1, .name = "BindablePropertyString.propertyValue" },
    .{ .key = 636, .field = 2, .name = "BindablePropertyNumber.propertyValue" },
    .{ .key = 637, .field = 0, .name = "BindablePropertyEnum.propertyValue" },
    .{ .key = 638, .field = 3, .name = "BindablePropertyColor.propertyValue" },
    .{ .key = 639, .field = 4, .name = "LayoutComponentStyle.linkCornerRadius" },
    .{ .key = 640, .field = 2, .name = "LayoutComponentStyle.cornerRadiusTL" },
    .{ .key = 641, .field = 2, .name = "LayoutComponentStyle.cornerRadiusTR" },
    .{ .key = 642, .field = 2, .name = "LayoutComponentStyle.cornerRadiusBL" },
    .{ .key = 643, .field = 2, .name = "LayoutComponentStyle.cornerRadiusBR" },
    .{ .key = 644, .field = 2, .name = "NestedArtboardLeaf.alignmentX" },
    .{ .key = 645, .field = 2, .name = "NestedArtboardLeaf.alignmentY" },
    .{ .key = 647, .field = 4, .name = "TransitionValueBooleanComparator.value" },
    .{ .key = 650, .field = 0, .name = "TransitionViewModelCondition.opValue" },
    .{ .key = 651, .field = 3, .name = "TransitionValueColorComparator.value" },
    .{ .key = 652, .field = 2, .name = "TransitionValueNumberComparator.value" },
    .{ .key = 653, .field = 0, .name = "TransitionValueIdComparator.value" },
    .{ .key = 654, .field = 1, .name = "TransitionValueStringComparator.value" },
    .{ .key = 655, .field = 0, .name = "LayoutSizingStyle.layoutWidthScaleType" },
    .{ .key = 656, .field = 0, .name = "LayoutSizingStyle.layoutHeightScaleType" },
    .{ .key = 660, .field = 0, .name = "DataBind.converterId" },
    .{ .key = 662, .field = 1, .name = "DataConverter.name" },
    .{ .key = 663, .field = 2, .name = "NestedArtboardLayout.instanceWidth" },
    .{ .key = 664, .field = 2, .name = "NestedArtboardLayout.instanceHeight" },
    .{ .key = 665, .field = 0, .name = "NestedArtboardLayout.instanceWidthUnitsValue" },
    .{ .key = 666, .field = 0, .name = "NestedArtboardLayout.instanceHeightUnitsValue" },
    .{ .key = 667, .field = 0, .name = "NestedArtboardLayout.instanceWidthScaleType" },
    .{ .key = 668, .field = 0, .name = "NestedArtboardLayout.instanceHeightScaleType" },
    .{ .key = 669, .field = 0, .name = "DataConverterRounder.decimals" },
    .{ .key = 672, .field = 0, .name = "NSlicerTileMode.patchIndex" },
    .{ .key = 673, .field = 0, .name = "NSlicerTileMode.style" },
    .{ .key = 675, .field = 2, .name = "Axis.offset" },
    .{ .key = 676, .field = 4, .name = "Axis.normalized" },
    .{ .key = 677, .field = 0, .name = "TransitionPropertyArtboardComparator.propertyType" },
    .{ .key = 679, .field = 0, .name = "DataConverterGroupItem.converterId" },
    .{ .key = 681, .field = 2, .name = "DataConverterOperationValue.operationValue" },
    .{ .key = 682, .field = 0, .name = "DataConverterOperation.operationType" },
    .{ .key = 683, .field = 0, .name = "Text.wrapValue" },
    .{ .key = 685, .field = 0, .name = "Text.verticalAlignValue" },
    .{ .key = 686, .field = 0, .name = "BindablePropertyInteger.propertyValue" },
    .{ .key = 687, .field = 0, .name = "ViewModelInstanceTrigger.propertyValue" },
    .{ .key = 689, .field = 0, .name = "TransitionValueTriggerComparator.value" },
    .{ .key = 690, .field = 2, .name = "DashPath.offset" },
    .{ .key = 691, .field = 4, .name = "DashPath.offsetIsPercentage" },
    .{ .key = 692, .field = 2, .name = "Dash.length" },
    .{ .key = 693, .field = 4, .name = "Dash.lengthIsPercentage" },
    .{ .key = 697, .field = 2, .name = "NSlicedNode.initialWidth" },
    .{ .key = 698, .field = 2, .name = "NSlicedNode.initialHeight" },
    .{ .key = 699, .field = 2, .name = "NSlicedNode.width" },
    .{ .key = 700, .field = 2, .name = "NSlicedNode.height" },
    .{ .key = 703, .field = 4, .name = "Text.fitFromBaseline" },
    .{ .key = 705, .field = 0, .name = "LayoutComponentStyle.flexBasisUnitsValue" },
    .{ .key = 706, .field = 2, .name = "LayoutComponent.fractionalWidth" },
    .{ .key = 707, .field = 2, .name = "LayoutComponent.fractionalHeight" },
    .{ .key = 708, .field = 0, .name = "ViewModelPropertyEnumSystem.enumType" },
    .{ .key = 709, .field = 0, .name = "DataEnumSystem.enumType" },
    .{ .key = 711, .field = 1, .name = "DataConverterOperationViewModel.sourcePathIds" },
    .{ .key = 713, .field = 0, .name = "DataConverterRangeMapper.interpolationType" },
    .{ .key = 714, .field = 0, .name = "DataConverterRangeMapper.interpolatorId" },
    .{ .key = 715, .field = 0, .name = "DataConverterRangeMapper.flags" },
    .{ .key = 716, .field = 2, .name = "DataConverterRangeMapper.minInput" },
    .{ .key = 717, .field = 2, .name = "DataConverterRangeMapper.maxInput" },
    .{ .key = 718, .field = 2, .name = "DataConverterRangeMapper.minOutput" },
    .{ .key = 719, .field = 2, .name = "DataConverterRangeMapper.maxOutput" },
    .{ .key = 722, .field = 0, .name = "DraggableConstraint.directionValue" },
    .{ .key = 724, .field = 4, .name = "ScrollConstraint.snap" },
    .{ .key = 725, .field = 0, .name = "ScrollBarConstraint.scrollConstraintId" },
    .{ .key = 726, .field = 0, .name = "ScrollConstraint.physicsId" },
    .{ .key = 727, .field = 0, .name = "ScrollConstraint.physicsTypeValue" },
    .{ .key = 728, .field = 2, .name = "ElasticScrollPhysics.friction" },
    .{ .key = 729, .field = 2, .name = "ElasticScrollPhysics.speedMultiplier" },
    .{ .key = 730, .field = 2, .name = "ElasticScrollPhysics.elasticFactor" },
    .{ .key = 731, .field = 0, .name = "ScrollPhysics.constraintId" },
    .{ .key = 734, .field = 4, .name = "ScrollBarConstraint.autoSize" },
    .{ .key = 743, .field = 0, .name = "DataConverterStringPad.length" },
    .{ .key = 744, .field = 1, .name = "DataConverterStringPad.text" },
    .{ .key = 745, .field = 0, .name = "DataConverterStringPad.padType" },
    .{ .key = 746, .field = 0, .name = "DataConverterStringTrim.trimType" },
    .{ .key = 747, .field = 0, .name = "ShapePaint.blendModeValue" },
    .{ .key = 748, .field = 0, .name = "Feather.spaceValue" },
    .{ .key = 749, .field = 2, .name = "Feather.strength" },
    .{ .key = 750, .field = 2, .name = "Feather.offsetX" },
    .{ .key = 751, .field = 2, .name = "Feather.offsetY" },
    .{ .key = 752, .field = 4, .name = "Feather.inner" },
    .{ .key = 756, .field = 2, .name = "DataConverterInterpolator.duration" },
    .{ .key = 757, .field = 0, .name = "DataConverterInterpolator.interpolationType" },
    .{ .key = 758, .field = 0, .name = "DataConverterInterpolator.interpolatorId" },
    .{ .key = 759, .field = 2, .name = "ScrollConstraint.scrollOffsetX" },
    .{ .key = 760, .field = 2, .name = "ScrollConstraint.scrollOffsetY" },
    .{ .key = 761, .field = 2, .name = "ScrollConstraint.scrollPercentX" },
    .{ .key = 762, .field = 2, .name = "ScrollConstraint.scrollPercentY" },
    .{ .key = 763, .field = 2, .name = "ScrollConstraint.scrollIndex" },
    .{ .key = 764, .field = 0, .name = "DataConverterToString.flags" },
    .{ .key = 765, .field = 0, .name = "DataConverterToString.decimals" },
    .{ .key = 766, .field = 1, .name = "DataConverterToString.colorFormat" },
    .{ .key = 770, .field = 4, .name = "Path.isHole" },
    .{ .key = 775, .field = 0, .name = "FormulaTokenOperation.operationType" },
    .{ .key = 776, .field = 0, .name = "FormulaTokenFunction.functionType" },
    .{ .key = 777, .field = 2, .name = "FormulaTokenValue.operationValue" },
    .{ .key = 778, .field = 0, .name = "TextTargetModifier.targetId" },
    .{ .key = 779, .field = 4, .name = "TextFollowPathModifier.radial" },
    .{ .key = 781, .field = 2, .name = "Shape.length" },
    .{ .key = 782, .field = 4, .name = "TextFollowPathModifier.orient" },
    .{ .key = 783, .field = 2, .name = "TextFollowPathModifier.start" },
    .{ .key = 784, .field = 2, .name = "TextFollowPathModifier.end" },
    .{ .key = 785, .field = 2, .name = "TextFollowPathModifier.strength" },
    .{ .key = 786, .field = 2, .name = "TextFollowPathModifier.offset" },
    .{ .key = 800, .field = 0, .name = "ArtboardComponentList.listSource" },
    .{ .key = 806, .field = 2, .name = "Node.computedLocalX" },
    .{ .key = 807, .field = 2, .name = "Node.computedLocalY" },
    .{ .key = 808, .field = 2, .name = "Node.computedWorldX" },
    .{ .key = 809, .field = 2, .name = "Node.computedWorldY" },
    .{ .key = 810, .field = 2, .name = "Node.computedWidth" },
    .{ .key = 811, .field = 2, .name = "Node.computedHeight" },
    .{ .key = 814, .field = 0, .name = "ViewModelInstanceSymbolListIndex.propertyValue" },
    .{ .key = 816, .field = 0, .name = "DataConverterNumberToList.viewModelId" },
    .{ .key = 817, .field = 1, .name = "TextInput.text" },
    .{ .key = 818, .field = 2, .name = "TextInput.selectionRadius" },
    .{ .key = 823, .field = 0, .name = "BindablePropertyId.propertyValue" },
    .{ .key = 824, .field = 0, .name = "ViewModelInstanceAsset.propertyValue" },
    .{ .key = 835, .field = 0, .name = "BindablePropertyList.propertyValue" },
    .{ .key = 836, .field = 3, .name = "CustomPropertyColor.propertyValue" },
    .{ .key = 846, .field = 0, .name = "ViewModelInstanceArtboard.propertyValue" },
    .{ .key = 848, .field = 0, .name = "ScriptedDrawable.scriptAssetId" },
    .{ .key = 850, .field = 4, .name = "ScrollConstraint.virtualize" },
    .{ .key = 851, .field = 4, .name = "ScrollConstraint.infinite" },
    .{ .key = 856, .field = 0, .name = "ArtboardComponentListOverride.instanceWidthUnitsValue" },
    .{ .key = 858, .field = 0, .name = "ArtboardComponentListOverride.artboardId" },
    .{ .key = 859, .field = 2, .name = "ArtboardComponentListOverride.instanceWidth" },
    .{ .key = 860, .field = 2, .name = "ArtboardComponentListOverride.instanceHeight" },
    .{ .key = 861, .field = 0, .name = "ArtboardComponentListOverride.instanceHeightUnitsValue" },
    .{ .key = 862, .field = 0, .name = "ArtboardComponentListOverride.instanceWidthScaleType" },
    .{ .key = 863, .field = 0, .name = "ArtboardComponentListOverride.instanceHeightScaleType" },
    .{ .key = 864, .field = 2, .name = "Node.computedRootX" },
    .{ .key = 865, .field = 2, .name = "Node.computedRootY" },
    .{ .key = 866, .field = 1, .name = "ScriptInputViewModelProperty.dataBindPathIds" },
    .{ .key = 868, .field = 1, .name = "StateMachineListenerSingle.viewModelPathIds" },
    .{ .key = 870, .field = 0, .name = "CustomPropertyTrigger.propertyValue" },
    .{ .key = 871, .field = 1, .name = "StateMachineFireTrigger.viewModelPathIds" },
    .{ .key = 872, .field = 0, .name = "CustomPropertyEnum.propertyValue" },
    .{ .key = 873, .field = 0, .name = "CustomPropertyEnum.enumId" },
    .{ .key = 874, .field = 0, .name = "ListPath.listSource" },
    .{ .key = 875, .field = 0, .name = "ViewModelProperty.symbolTypeValue" },
    .{ .key = 876, .field = 0, .name = "ScriptInputArtboard.artboardId" },
    .{ .key = 887, .field = 0, .name = "DataConverterFormula.randomModeValue" },
    .{ .key = 888, .field = 2, .name = "ListFollowPathConstraint.distanceEnd" },
    .{ .key = 889, .field = 2, .name = "ListFollowPathConstraint.distanceOffset" },
    .{ .key = 891, .field = 4, .name = "ScrollConstraint.interactive" },
    .{ .key = 892, .field = 0, .name = "ScriptedDataConverter.scriptAssetId" },
    .{ .key = 893, .field = 0, .name = "ScriptAsset.generatorFunctionRef" },
    .{ .key = 894, .field = 2, .name = "ScrollConstraint.threshold" },
    .{ .key = 895, .field = 4, .name = "NestedArtboard.isPaused" },
    .{ .key = 907, .field = 2, .name = "NestedArtboard.speed" },
    .{ .key = 908, .field = 2, .name = "NestedArtboard.quantize" },
    .{ .key = 911, .field = 1, .name = "FileAssetContents.signature" },
    .{ .key = 912, .field = 0, .name = "ScriptedPathEffect.scriptAssetId" },
    .{ .key = 914, .field = 4, .name = "ScriptAsset.isModule" },
    .{ .key = 920, .field = 1, .name = "DataBindPath.path" },
    .{ .key = 921, .field = 4, .name = "DataBindPath.isRelative" },
    .{ .key = 922, .field = 0, .name = "TargetEffect.targetId" },
    .{ .key = 926, .field = 1, .name = "TextAsset.folderPath" },
    .{ .key = 930, .field = 0, .name = "ScriptedListenerAction.scriptAssetId" },
    .{ .key = 931, .field = 0, .name = "ScriptedTransitionCondition.scriptAssetId" },
    .{ .key = 932, .field = 0, .name = "Text.textRunListSource" },
    .{ .key = 934, .field = 0, .name = "ArtboardListMapRule.artboardId" },
    .{ .key = 935, .field = 0, .name = "ArtboardListMapRule.viewModelId" },
    .{ .key = 952, .field = 0, .name = "FocusActionTarget.targetId" },
    .{ .key = 953, .field = 4, .name = "FocusData.canFocus" },
    .{ .key = 954, .field = 4, .name = "FocusData.canTouch" },
    .{ .key = 955, .field = 4, .name = "FocusData.canTraverse" },
    .{ .key = 956, .field = 0, .name = "FocusData.edgeBehaviorValue" },
    .{ .key = 957, .field = 0, .name = "ViewModelProperty.componentProps" },
    .{ .key = 962, .field = 0, .name = "ListenerInputTypeEvent.eventId" },
    .{ .key = 963, .field = 1, .name = "ListenerInputTypeViewModel.viewModelPathIds" },
    .{ .key = 965, .field = 0, .name = "ListenerInputType.listenerTypeValue" },
    .{ .key = 966, .field = 0, .name = "ViewModelInstanceList.listSource" },
    .{ .key = 971, .field = 0, .name = "KeyboardInput.keyType" },
    .{ .key = 972, .field = 0, .name = "KeyboardInput.keyPhase" },
    .{ .key = 973, .field = 0, .name = "KeyboardInput.modifiers" },
    .{ .key = 974, .field = 0, .name = "Image.fit" },
    .{ .key = 975, .field = 2, .name = "Image.alignmentX" },
    .{ .key = 976, .field = 2, .name = "Image.alignmentY" },
    .{ .key = 977, .field = 0, .name = "TransitionPropertyComponentComparator.objectId" },
    .{ .key = 978, .field = 0, .name = "TransitionPropertyComponentComparator.propertyKey" },
    .{ .key = 979, .field = 4, .name = "TextInput.multiline" },
    .{ .key = 980, .field = 0, .name = "ListenerAction.flags" },
    .{ .key = 981, .field = 0, .name = "ViewModel.viewModelType" },
    .{ .key = 982, .field = 0, .name = "SemanticData.role" },
    .{ .key = 983, .field = 1, .name = "SemanticData.label" },
    .{ .key = 984, .field = 1, .name = "SemanticData.value" },
    .{ .key = 985, .field = 1, .name = "SemanticData.hint" },
    .{ .key = 986, .field = 0, .name = "SemanticData.headingLevel" },
    .{ .key = 987, .field = 0, .name = "SemanticData.traitFlags" },
    .{ .key = 988, .field = 0, .name = "SemanticData.stateFlags" },
    .{ .key = 989, .field = 4, .name = "SemanticData.isExpandable" },
    .{ .key = 990, .field = 4, .name = "SemanticData.isSelectable" },
    .{ .key = 991, .field = 4, .name = "SemanticData.isCheckable" },
    .{ .key = 992, .field = 4, .name = "SemanticData.isToggleable" },
    .{ .key = 993, .field = 4, .name = "SemanticData.isRequirable" },
    .{ .key = 994, .field = 4, .name = "SemanticData.isEnablable" },
    .{ .key = 995, .field = 4, .name = "SemanticData.isFocusable" },
    .{ .key = 996, .field = 4, .name = "SemanticData.isExpanded" },
    .{ .key = 997, .field = 4, .name = "SemanticData.isSelected" },
    .{ .key = 998, .field = 0, .name = "SemanticData.isChecked" },
    .{ .key = 1000, .field = 4, .name = "SemanticData.isToggled" },
    .{ .key = 1001, .field = 4, .name = "SemanticData.isRequired" },
    .{ .key = 1002, .field = 4, .name = "SemanticData.isDisabled" },
    .{ .key = 1003, .field = 4, .name = "SemanticData.isFocused" },
    .{ .key = 1004, .field = 4, .name = "SemanticData.isHidden" },
    .{ .key = 1005, .field = 4, .name = "SemanticData.isLiveRegion" },
    .{ .key = 1006, .field = 4, .name = "SemanticData.isReadOnly" },
    .{ .key = 1007, .field = 4, .name = "SemanticData.isModal" },
    .{ .key = 1008, .field = 4, .name = "SemanticData.isObscured" },
    .{ .key = 1009, .field = 4, .name = "SemanticData.isMultiline" },
    .{ .key = 1010, .field = 0, .name = "SemanticInput.actionType" },
    .{ .key = 1011, .field = 0, .name = "FocusActionTraversal.traversalKind" },
    .{ .key = 1014, .field = 4, .name = "NestedArtboard.isStateful" },
    .{ .key = 1015, .field = 0, .name = "ScriptedInterpolator.scriptAssetId" },
    .{ .key = 1018, .field = 0, .name = "GamepadInput.mapping" },
    .{ .key = 1019, .field = 0, .name = "GamepadInput.inputIndex" },
    .{ .key = 1020, .field = 0, .name = "GamepadInput.buttonPhase" },
    .{ .key = 1021, .field = 0, .name = "GamepadInput.kind" },
    .{ .key = 1022, .field = 0, .name = "ScriptAsset.serializedImplementedMethods" },
    .{ .key = 1023, .field = 2, .name = "ScrollConstraint.velocityX" },
    .{ .key = 1024, .field = 2, .name = "ScrollConstraint.velocityY" },
    .{ .key = 1025, .field = 4, .name = "ScrollConstraint.scrollActive" },
    .{ .key = 1026, .field = 0, .name = "Text.verticalTrimValue" },
    .{ .key = 1027, .field = 0, .name = "Text.verticalTrimTopValue" },
    .{ .key = 1028, .field = 0, .name = "Text.verticalTrimBottomValue" },
    .{ .key = 1029, .field = 2, .name = "ScrollConstraint.dragMultiplier" },
    .{ .key = 1033, .field = 0, .name = "FocusData.focusFlags" },
    .{ .key = 1040, .field = 2, .name = "ComponentOrigin.originX" },
    .{ .key = 1041, .field = 2, .name = "ComponentOrigin.originY" },
    .{ .key = 1045, .field = 0, .name = "LayoutComponentStyle.justifyItemsValue" },
    .{ .key = 1046, .field = 0, .name = "LayoutSizingStyle.justifySelfValue" },
    .{ .key = 1047, .field = 0, .signed = true, .name = "GridItemPlacement.gridColumn" },
    .{ .key = 1048, .field = 0, .signed = true, .name = "GridItemPlacement.gridRow" },
    .{ .key = 1049, .field = 0, .name = "GridItemPlacement.gridColumnSpan" },
    .{ .key = 1050, .field = 0, .name = "GridItemPlacement.gridRowSpan" },
    .{ .key = 1057, .field = 2, .name = "LayoutNodeStyle.fractionalWidth" },
    .{ .key = 1058, .field = 2, .name = "LayoutNodeStyle.fractionalHeight" },
    .{ .key = 1059, .field = 0, .name = "LayoutComponentStyle.layoutTypeValue" },
    .{ .key = 1061, .field = 0, .name = "GridTrack.collection" },
    .{ .key = 1062, .field = 0, .name = "GridTrack.trackType" },
    .{ .key = 1063, .field = 2, .name = "GridTrack.trackValue" },
    .{ .key = 1064, .field = 0, .name = "GridTrack.trackMaxType" },
    .{ .key = 1065, .field = 2, .name = "GridTrack.trackMaxValue" },
    .{ .key = 1066, .field = 2, .name = "LayoutNodeStyle.width" },
    .{ .key = 1067, .field = 2, .name = "LayoutNodeStyle.height" },
    .{ .key = 1068, .field = 0, .signed = true, .name = "KeyFrameInt.value" },
    .{ .key = 1069, .field = 2, .name = "ScrollConstraint.computedContentWidth" },
    .{ .key = 1070, .field = 2, .name = "ScrollConstraint.computedContentHeight" },
    .{ .key = 1071, .field = 2, .name = "TextStyleBackground.cornerRadius" },
    .{ .key = 1073, .field = 0, .name = "ImageAsset.samplerFilter" },
    .{ .key = 1074, .field = 0, .name = "ImageAsset.samplerWrapX" },
    .{ .key = 1075, .field = 0, .name = "ImageAsset.samplerWrapY" },
    .{ .key = 1076, .field = 0, .name = "Image.samplerFilter" },
    .{ .key = 1077, .field = 0, .name = "Image.samplerWrapX" },
    .{ .key = 1078, .field = 0, .name = "Image.samplerWrapY" },
    .{ .key = 1087, .field = 0, .name = "ScriptModuleAsset.language" },
    .{ .key = 1094, .field = 0, .name = "TextInput.verticalAlignValue" },
    .{ .key = 1095, .field = 4, .name = "TextInput.obscured" },
    .{ .key = 1098, .field = 4, .name = "NestedArtboardLeaf.fitToLayoutParent" },
    .{ .key = 1099, .field = 4, .name = "TextInput.selectAllOnFocus" },
    .{ .key = 1103, .field = 2, .name = "LinearGradient.transformX" },
    .{ .key = 1104, .field = 2, .name = "LinearGradient.transformY" },
    .{ .key = 1105, .field = 2, .name = "LinearGradient.transformRotation" },
    .{ .key = 1106, .field = 2, .name = "LinearGradient.transformScaleX" },
    .{ .key = 1107, .field = 2, .name = "LinearGradient.transformScaleY" },
    .{ .key = 1124, .field = 1, .name = "TextInput.language" },
    .{ .key = 1125, .field = 0, .name = "TextInput.languageId" },
    .{ .key = 1126, .field = 1, .name = "Text.language" },
    .{ .key = 1127, .field = 0, .name = "Text.languageId" },
    .{ .key = 1128, .field = 1, .name = "TextValueRun.language" },
    .{ .key = 1129, .field = 0, .name = "TextValueRun.languageId" },
    .{ .key = 1137, .field = 0, .name = "StateMachineListener.listenerFlags" },
};

// Rive numbers objects by claimsArtboardSlot, independently of parent
// presence. Artboards start a new slot list. Script inputs need a nonzero
// parentId. See oracle/check_artboard_slots.py for the C++ registry probe.
fn claimsArtboardSlot(key: u64, parent: i64) bool {
    return switch (key) {
        2, 3, 4, 5, 6, 7, 8, 16, 17, 18, 19, 20,
        22, 24, 28, 34, 35, 40, 41, 42, 43, 44, 45, 46,
        47, 48, 49, 51, 52, 81, 82, 83, 87, 88, 89, 92,
        95, 96, 98, 100, 108, 109, 110, 111, 113, 122, 123, 124,
        127, 128, 129, 130, 131, 134, 135, 136, 137, 138, 144, 147,
        148, 154, 158, 159, 162, 163, 164, 165, 174, 407, 409, 420,
        426, 428, 432, 433, 437, 441, 442, 444, 449, 451, 452, 491,
        493, 494, 495, 501, 506, 507, 508, 513, 521, 522, 533, 547,
        548, 559, 566, 569, 571, 572, 573, 574, 575, 586, 587, 592,
        599, 603, 606, 613, 616, 619, 625, 637, 640, 644, 645, 648,
        653, 663, 664, 668, 670, 972, 974, 1035, 1039, 1044, 1057, 1058,
        1066, 1068, 1069, 1089, 1101 => true,
        611, 612, 618, 621, 626, 627, 631 => parent > 0,
        else => false,
    };
}

// Legacy parented records without a factory entry reserve a null position.
// Key 9 has a schema name but is abstract in CoreRegistry.
fn reservesNullSlot(key: u64, name: ?[:0]const u8, parent: i64) bool {
    return parent >= 0 and (key == 9 or name == null);
}

fn typeName(key: u64) ?[:0]const u8 {
    const e = zsearch(TypeKeyEntry, key, &type_keys, struct {
        fn f(t: TypeKeyEntry) u64 { return t.key; }
    }.f) orelse return null;
    return e.name;
}

fn propEntry(key: u16) ?PropEntry {
    return zsearch(PropEntry, key, &prop_entries, struct {
        fn f(t: PropEntry) u64 { return t.key; }
    }.f);
}

pub fn propertyFieldId(key: u16) i32 {
    const entry = propEntry(key) orelse return -1;
    return entry.field;
}

fn readVarU64(b: []const u8, pos: *usize) ?u64 {
    var v: u64 = 0;
    var s: u6 = 0;
    while (pos.* < b.len) {
        const byte = b[pos.*];
        pos.* += 1;
        if (s == 63 and byte > 1) return null;
        v |= @as(u64, byte & 0x7f) << s;
        if (byte & 0x80 == 0) return v;
        s += 7;
    }
    return null;
}

fn readU32(b: []const u8, pos: *usize) ?u32 {
    if (pos.* + 4 > b.len) return null;
    const v = le32(b, pos.*);
    pos.* += 4;
    return v;
}

fn le32(b: []const u8, o: usize) u32 {
    return b[o] | (@as(u32, b[o + 1]) << 8) | (@as(u32, b[o + 2]) << 16) | (@as(u32, b[o + 3]) << 24);
}

fn skipValue(b: []const u8, pos: *usize, field: i8) bool {
    switch (field) {
        0 => _ = readVarU64(b, pos) orelse return false,
        1 => {
            const n = readVarU64(b, pos) orelse return false;
            if (pos.* + n > b.len) return false;
            pos.* += @intCast(n);
        },
        2, 3 => {
            if (pos.* + 4 > b.len) return false;
            pos.* += 4;
        },
        4 => {
            if (pos.* + 1 > b.len) return false;
            pos.* += 1;
        },
        else => return false,
    }
    return true;
}

pub const PropValue = union(enum) {
    uint: u64,
    sint: i32,
    dbl: f32,
    color: u32,
    boolean: bool,
    bytes: []const u8,
};

pub const Prop = struct { key: u16, name: [:0]const u8, field: i8, value: PropValue };

pub const RivObj = struct { type_key: u64, type_name: ?[:0]const u8, parent: i64, parent_obj: i64, style_obj: i64, slot: i64, props: []Prop };

fn integerValue(raw: u64, signed: bool) ?PropValue {
    // CoreIntType shares wire ID 0 with uint. Only known signed
    // properties use zigzag. Unknown ToC entries stay unsigned.
    if (!signed) return .{ .uint = raw };
    const bits = std.math.cast(u32, raw) orelse return null;
    const magnitude: i32 = @intCast(bits >> 1);
    return .{ .sint = if (bits & 1 == 0) magnitude else ~magnitude };
}

fn readValue(b: []const u8, pos: *usize, field: i8, signed: bool) ?PropValue {
    switch (field) {
        0 => {
            const raw = readVarU64(b, pos) orelse return null;
            return integerValue(raw, signed);
        },
        1 => {
            const n = readVarU64(b, pos) orelse return null;
            if (pos.* + n > b.len) return null;
            const s = b[pos.*..pos.* + @as(usize, @intCast(n))];
            pos.* += @intCast(n);
            return .{ .bytes = s };
        },
        2, 3 => {
            if (pos.* + 4 > b.len) return null;
            const v = le32(b, pos.*);
            pos.* += 4;
            if (field == 2) return .{ .dbl = @bitCast(v) };
            return .{ .color = v };
        },
        4 => {
            if (pos.* + 1 > b.len) return null;
            const v = b[pos.*] == 1;
            pos.* += 1;
            return .{ .boolean = v };
        },
        else => return null,
    }
}

// ---- decode (decodeImpl minus runtime state) ------------------------------
pub const Decoded = struct {
    objects: []RivObj,
    artboards: []usize, // object indices of each Artboard, stream order
    ver_major: u64 = 0,
    ver_minor: u64 = 0,
};

// Wire inspection must remain possible for malformed fixtures. Scene
// admission additionally applies Drawable::onAddedDirty's enum check.
// Drawable property 23 is distinct from ShapePaint's inheritable 747.
pub fn validateDrawableBlends(dec: *const Decoded) error{InvalidDrawableBlendMode}!void {
    for (dec.objects) |obj| {
        for (obj.props) |prop| {
            if (prop.key != 23) continue;
            switch (prop.value.uint) {
                3, 12, 14...28 => {},
                else => return error.InvalidDrawableBlendMode,
            }
        }
    }
}

test "list override axes decode without a ToC and only Rive major 7 is admitted" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const record = "\xde\x04\xd8\x06\x01\xdd\x06\x02\xde\x06\x03\xdf\x06\x04\x00";
    const d = decode(a, "RIVE\x07\x63\x00\x00" ++ record) orelse return error.Decode;
    try std.testing.expectEqual(99, d.ver_minor);
    // An oversized major must not wrap back to 7.
    try std.testing.expect(decode(a, "RIVE\x87\x80\x80\x80\x80\x80\x80\x80\x80\x02\x00\x00\x00" ++ record) == null);
    for ([_]u16{ 856, 861, 862, 863 }, 1..) |k, x| try std.testing.expectEqual(x, propUK(d.objects[0].props, k, 0));
    try std.testing.expect(decode(a, "RIVE\x06\x00\x00\x00" ++ record) == null);
    try std.testing.expect(decode(a, "RIVE\x08\x00\x00\x00" ++ record) == null);
}

test "signed grid lines retain wire class zero and unsigned spans and ToC keys stay unsigned" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Unknown key 2000 in ToC, column -1, row -65, span 3, extension 3.
    const d = decode(a, "RIVE\x07\x00\x00\xd0\x0f\x00\x00\x00\x00\x00" ++
        "\xac\x08\x97\x08\x01\x98\x08\x81\x01\x99\x08\x03\xd0\x0f\x03\x00") orelse return error.Decode;
    const props = d.objects[0].props;
    for (props) |p| try std.testing.expectEqual(0, p.field);
    try std.testing.expectEqual(-1, propByKeyK(props, 1047).?.sint);
    try std.testing.expectEqual(-65, propByKeyK(props, 1048).?.sint);
    try std.testing.expectEqual(3, propUK(props, 1049, 0));
    try std.testing.expectEqual(3, propUK(props, 2000, 0));
    const prefix = "RIVE\x07\x00\x00\x00\xac\x08\x97\x08";
    const bounds = decode(a, prefix ++ "\xff\xff\xff\xff\x0f\x98\x08\xfe\xff\xff\xff\x0f\x00") orelse return error.Decode;
    try std.testing.expectEqual(std.math.minInt(i32), bounds.objects[0].props[0].value.sint);
    try std.testing.expectEqual(std.math.maxInt(i32), bounds.objects[0].props[1].value.sint);
    try std.testing.expect(decode(a, prefix ++ "\x80\x80\x80\x80\x10\x00") == null);
    try std.testing.expect(decode(a, prefix ++ "\x80") == null);
}

test "KeyFrameInt holds negative values until the next key and defaults to zero" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = decode(a, "RIVE\x07\x00\x00\x00\x01\x00\x1f\x00\x19\x33\x01\x00\x1a\x35\x97\x08\x00" ++
        "\xab\x08\x44\x01\xac\x08\x03\x00\xab\x08\x43\x3c\x00") orelse return error.Decode;
    const tracks = extractTracks(a, &d);
    try std.testing.expectEqual(1, tracks.len);
    try std.testing.expectEqual(1047, tracks[0].prop_key);
    try std.testing.expectEqual(-2, evalKf(&tracks[0], 0));
    try std.testing.expectEqual(-2, evalKf(&tracks[0], 29));
    try std.testing.expectEqual(0, evalKf(&tracks[0], 30));
}

test "drawable import rejects solar-system's malformed blend without excluding additive" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    for ([_][]const u8{ "solar-system.riv", "additive_blendmode_test.riv" }, 0..) |file, i| {
        const name = try std.fs.path.join(alloc, &.{ "rive-cpp/tests/unit_tests/assets", file });
        const bytes = try std.fs.cwd().readFileAlloc(alloc, name, 1024 * 1024);
        const dec = decode(alloc, bytes) orelse return error.Decode;
        if (i == 0) {
            try std.testing.expectError(error.InvalidDrawableBlendMode, validateDrawableBlends(&dec));
            for (dec.objects) |obj| {
                for (obj.props) |*prop| {
                    if (prop.key == 23 and prop.value.uint == 5) prop.value.uint = 3;
                }
            }
        }
        try validateDrawableBlends(&dec);
    }
}

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) ?Decoded {
    var pos: usize = 0;
    if (bytes.len < 4 or !std.mem.eql(u8, bytes[0..4], "RIVE")) return null;
    pos = 4;
    const ver_major = readVarU64(bytes, &pos) orelse return null;
    if (ver_major != 7) return null; // rive::File::majorVersion
    const ver_minor = readVarU64(bytes, &pos) orelse return null;
    _ = readVarU64(bytes, &pos) orelse return null;

    var toc_keys = std.ArrayList(u16).empty;
    defer toc_keys.deinit(allocator);
    while (true) {
        const k = readVarU64(bytes, &pos) orelse return null;
        if (k == 0) break;
        toc_keys.append(allocator, @intCast(k)) catch return null;
    }
    var toc_field = std.AutoHashMap(u16, i8).init(allocator);
    defer toc_field.deinit();
    {
        var cur: u32 = 0;
        var bit: u4 = 8;
        for (toc_keys.items) |k| {
            if (bit == 8) {
                cur = readU32(bytes, &pos) orelse return null;
                bit = 0;
            }
            toc_field.put(k, @intCast((cur >> bit) & 3)) catch return null;
            bit += 2;
        }
    }

    var objects = std.ArrayList(RivObj).empty;
    var obj_i: usize = 0;
    var ok = true;
    decode: while (pos < bytes.len) {
        const typeKey = readVarU64(bytes, &pos) orelse { ok = false; break; };
        const tn = typeName(typeKey);
        var props = std.ArrayList(Prop).empty;
        var parent: i64 = -1;
        var style_id: i64 = -1;
        while (true) {
            const pk = readVarU64(bytes, &pos) orelse { ok = false; break :decode; };
            if (pk == 0) break;
            const pkey: u16 = @intCast(pk);
            const entry = propEntry(pkey) orelse PropEntry{
                .key = pkey, .field = toc_field.get(pkey) orelse -1, .name = "?",
            };
            const field = entry.field;
            if (field == -1) { ok = false; break :decode; }
            const value = readValue(bytes, &pos, field, entry.signed) orelse { ok = false; break :decode; };
            const nm = entry.name;
            if (pk == 5) { if (value == .uint) parent = @intCast(value.uint); }
            else if (pk == 272) { if (value == .uint) style_id = @intCast(value.uint); }
            props.append(allocator, .{ .key = pkey, .name = nm, .field = field, .value = value }) catch { ok = false; break :decode; };
        }
        const powned = props.toOwnedSlice(allocator) catch props.items;
        objects.append(allocator, .{ .type_key = typeKey, .type_name = tn, .parent = parent, .parent_obj = -1, .style_obj = style_id, .slot = -1, .props = powned }) catch { ok = false; break; };
        obj_i += 1;
    }

    var slot_of = allocator.alloc(i64, objects.items.len) catch return null;
    defer allocator.free(slot_of);
    @memset(slot_of, -1);
    var cur = std.ArrayList(usize).empty;
    defer cur.deinit(allocator);
    var artboards = std.ArrayList(usize).empty;
    defer artboards.deinit(allocator);
    var slot_maps = std.ArrayList(std.ArrayList(i64)).empty;
    defer {
        for (slot_maps.items) |*m| m.deinit(allocator);
        slot_maps.deinit(allocator);
    }
    for (objects.items, 0..) |*o, i| {
        if (o.type_key == 1) {
            cur.clearRetainingCapacity();
            cur.append(allocator, i) catch return null;
            artboards.append(allocator, i) catch return null;
            var m = std.ArrayList(i64).empty;
            m.append(allocator, @intCast(i)) catch return null;
            slot_maps.append(allocator, m) catch return null;
            slot_of[i] = 0;
        } else if (slot_maps.items.len > 0) {
            const slots = &slot_maps.items[slot_maps.items.len - 1];
            if (claimsArtboardSlot(o.type_key, o.parent)) {
                slot_of[i] = @intCast(slots.items.len);
                slots.append(allocator, @intCast(i)) catch return null;
            } else if (reservesNullSlot(o.type_key, o.type_name, o.parent)) {
                slots.append(allocator, -1) catch return null;
            }
        }
    }
    for (objects.items, 0..) |*o, i| { o.slot = slot_of[i]; }
    for (objects.items, 0..) |*o, i| {
        if (artboards.items.len == 0 or i < artboards.items[0]) continue;
        var owner: usize = 0;
        for (artboards.items) |ab| { if (ab <= i) owner = ab else break; }
        var mi: usize = 0;
        for (artboards.items, 0..) |ab, j| { if (ab == owner) { mi = j; break; } }
        const smap = slot_maps.items[mi].items;
        if (o.parent >= 0 and o.parent < @as(i64, @intCast(smap.len))) {
            o.parent_obj = @intCast(smap[@intCast(o.parent)]);
        }
    }
    for (objects.items, 0..) |*o, i| {
        if (o.style_obj < 0) continue;
        if (artboards.items.len == 0 or i < artboards.items[0]) continue;
        var owner: usize = 0;
        for (artboards.items) |ab| { if (ab <= i) owner = ab else break; }
        var mi: usize = 0;
        for (artboards.items, 0..) |ab, j| { if (ab == owner) { mi = j; break; } }
        const smap = slot_maps.items[mi].items;
        if (o.style_obj < @as(i64, @intCast(smap.len))) {
            o.style_obj = @intCast(smap[@intCast(o.style_obj)]);
        } else o.style_obj = -1;
    }

    if (!ok or pos != bytes.len) return null;
    return .{
        .objects = objects.toOwnedSlice(allocator) catch return null,
        .artboards = artboards.toOwnedSlice(allocator) catch return null,
        .ver_major = ver_major,
        .ver_minor = ver_minor,
    };
}

// ---- keyframes as data (Spike 4) -----------------------------------------
// The .riv keyframe stream (KeyedObject -> KeyedProperty -> KeyFrame*, a flat
// parentless stream) is extracted ONCE at compile time into self-contained
// typed tracks. The runtime never sees the object graph; it evaluates
// evalKf(track, clock). Rive is a frontend for this substrate.

fn propByKeyK(props: []const Prop, key: u16) ?PropValue {
    for (props) |p| if (p.key == key) return p.value;
    return null;
}
fn propFK(props: []const Prop, key: u16, default: f32) f32 {
    if (propByKeyK(props, key)) |v| return switch (v) { .dbl => |f| f, else => default };
    return default;
}
fn propUK(props: []const Prop, key: u16, default: u64) u64 {
    if (propByKeyK(props, key)) |v| return switch (v) { .uint => |u| u, else => default };
    return default;
}

pub const Ease = struct {
    x1: f32, y1: f32, x2: f32, y2: f32, itype: u8,
    // ElasticInterpolator(174) params — unused by cubic itypes.
    amp: f32 = 1.0, period: f32 = 1.0, easing: u8 = 1,
};
pub const KfKey = struct {
    frame: f64,   // ticks = frame * 30 / fps
    value: f64,   // scalar value (KeyFrameDouble)
    interp: u8,   // 0=hold, 1=linear, 3=cubic (ease)
    ease: ?Ease,  // resolved cubic ease, baked at extraction
};
pub fn quantizeFps(props: []const Prop) f64 {
    const flag = propByKeyK(props, 376) orelse return 0;
    if (flag != .boolean or !flag.boolean) return 0;
    return if (propByKeyK(props, 56)) |v| switch (v) {
        .uint => |u| @floatFromInt(u),
        .dbl => |d| d,
        else => 60,
    } else 60;
}

pub const KfTrack = struct {
    quantize_fps: f64 = 0, // zero preserves continuous playback
    ab: i64,        // owning animation's artboard (scopes slot/key)
    obj_slot: u64,
    prop_key: u16,
    keys: []KfKey,  // sorted by frame (ticks = frame·30/fps)
    speed: f64,     // LinearAnimation.speed (prop 58) — clock multiplier
    loop: u8,       // LinearAnimation.loopValue (prop 59): 0 oneShot, 1 loop, 2 pingPong
    duration: f64,  // work range in ticks (hiF - loF)·30/fps
    start: f64 = 0.0, // work-area lo in ticks (workStart·30/fps); 0 = none
    span: f64 = 0.0,  // work-area range in ticks; 0 = fall back to duration
    owner: i64 = -1, // LinearAnimation objidx that owns this track (-1 = none)
};

// ---- artboard m_Objects claim index --------------------------------------
// Shared by extractTracks (keyframe interpolatorId, prop 69) and extractSm
// (StateTransition.interpolatorId, prop 350): both resolve an id that indexes
// the owning artboard's slot-claiming object list, not the file array.

const ClaimKey = struct { ab: i64, slot: i64 };

const ObjectClaims = struct {
    artboard: []i64, // stream-attributed owning artboard objidx (-1 = none)
    owner: []i64, // owning KeyframeAnimation/LinearAnimation objidx (-1 = none)
    claimMap: std.AutoHashMap(ClaimKey, usize), // (artboard objidx, m_Objects idx) -> file objidx
};

fn emptyClaims(allocator: std.mem.Allocator) ObjectClaims {
    return .{ .artboard = &.{}, .owner = &.{}, .claimMap = std.AutoHashMap(ClaimKey, usize).init(allocator) };
}

fn buildObjectClaims(allocator: std.mem.Allocator, dec: *const Decoded) ObjectClaims {
    const n = dec.objects.len;
    const empty = emptyClaims(allocator);
    const artboard = allocator.alloc(i64, n) catch return empty;
    const owner = allocator.alloc(i64, n) catch return empty;
    var curAb: i64 = -1;
    var curAnim: i64 = -1;
    for (dec.objects, 0..) |*o, i| {
        if (o.type_key == 1) curAb = @intCast(i);
        artboard[i] = curAb;
        if ((o.type_key == 31 or o.type_key == 61)) { curAnim = @intCast(i); owner[i] = -1; continue; }
        owner[i] = curAnim;
        if (!isKfCluster(o.type_key, o.type_name)) curAnim = -1;
    }
    // Interpolator IDs and parent IDs address the same artboard list.
    // Reuse the decoded slots, including gaps left by null imports.
    var claimMap = std.AutoHashMap(ClaimKey, usize).init(allocator);
    for (dec.objects, 0..) |*o, i| {
        if (o.slot < 0 or artboard[i] < 0) continue;
        claimMap.put(.{ .ab = artboard[i], .slot = o.slot }, i) catch {};
    }
    return .{ .artboard = artboard, .owner = owner, .claimMap = claimMap };
}

// Ease params for an interpolator object; null for types we don't evaluate
// (caller decides how loudly to surface that).
pub fn easeFromInterpolatorObj(io: *const RivObj) ?Ease {
    return switch (io.type_key) {
        28, 138 => .{ .x1 = propFK(io.props, 63, 0.42), .y1 = propFK(io.props, 64, 0.0), .x2 = propFK(io.props, 65, 0.58), .y2 = propFK(io.props, 66, 1.0), .itype = @intCast(io.type_key) },
        174 => blk: {
            const per0 = propFK(io.props, 407, 1.0);
            break :blk .{ .x1 = 0, .y1 = 0, .x2 = 0, .y2 = 0, .itype = 174,
                .amp = propFK(io.props, 406, 1.0),
                .period = if (per0 == 0) 0.5 else per0,
                .easing = @intCast(propUK(io.props, 405, 1)) };
        },
        else => null,
    };
}

// Owning artboard object index via the parent_obj chain (SM graph objects
// can precede their artboard in stream order, so stream attribution is
// wrong for them — the parent chain is authoritative).
fn owningArtboardIdx(dec: *const Decoded, idx: usize) i64 {
    var p: i64 = @intCast(idx);
    var depth: usize = 0;
    while (depth < 64) : (depth += 1) {
        if (p < 0 or p >= dec.objects.len) return -1;
        const o = &dec.objects[@intCast(p)];
        if (o.type_key == 1) return p;
        p = o.parent_obj;
    }
    return -1;
}

// Resolve an interpolatorId (prop 69/350-style m_Objects index) against the
// artboard's claim list and return its ease params, or null when the slot is
// empty or the type is unsupported.
pub fn resolveInterpolatorEase(allocator: std.mem.Allocator, dec: *const Decoded, abIdx: i64, iid: u64) ?Ease {
    if (abIdx < 0) return null;
    const claims = buildObjectClaims(allocator, dec);
    defer claims.claimMap.deinit();
    const ioIdx = claims.claimMap.get(.{ .ab = abIdx, .slot = @intCast(iid) }) orelse return null;
    return easeFromInterpolatorObj(&dec.objects[ioIdx]);
}

fn cubicBezierAt(t: f32, a1: f32, a2: f32) f32 {
    return (((1.0 - 3.0 * a2 + 3.0 * a1) * t + (3.0 * a2 - 6.0 * a1)) * t + (3.0 * a1)) * t;
}
fn cubicSlopeAt(t: f32, a1: f32, a2: f32) f32 {
    return 3.0 * (1.0 - 3.0 * a2 + 3.0 * a1) * t * t + 2.0 * (3.0 * a2 - 6.0 * a1) * t + (3.0 * a1);
}
// ElasticEase (rive-cpp animation/elastic_ease.cpp): amplitude/period with a
// precomputed phase shift s; easing 0=easeIn 1=easeOut 2=easeInOut.
fn elasticActualAmp(time: f64, amp: f64, s: f64) f64 {
    if (amp < 1.0) {
        const t = @abs(s);
        const at = @abs(time);
        if (at < t) {
            const l = at / t;
            return amp * l + (1.0 - l);
        }
    }
    return amp;
}

fn elasticTransform(factor: f64, amp: f64, period: f64, easing: u8) f64 {
    const s = if (amp < 1.0) period / 4.0 else period / (2.0 * std.math.pi) * std.math.asin(1.0 / amp);
    switch (easing) {
        0 => { // easeIn
            const time = factor - 1.0;
            const aa = elasticActualAmp(time, amp, s);
            return -(aa * std.math.pow(f64, 2.0, 10.0 * time) *
                std.math.sin((-time - s) * (2.0 * std.math.pi) / period));
        },
        2 => { // easeInOut
            const time = factor * 2.0 - 1.0;
            const aa = elasticActualAmp(time, amp, s);
            if (time < 0.0) {
                return -0.5 * aa * std.math.pow(f64, 2.0, 10.0 * time) *
                    std.math.sin((-time - s) * (2.0 * std.math.pi) / period);
            }
            return 0.5 * (aa * std.math.pow(f64, 2.0, 10.0 * -time) *
                std.math.sin((time - s) * (2.0 * std.math.pi) / period)) + 1.0;
        },
        1 => { // easeOut
            const aa = elasticActualAmp(factor, amp, s);
            return aa * std.math.pow(f64, 2.0, 10.0 * -factor) *
                std.math.sin((factor - s) * (2.0 * std.math.pi) / period) + 1.0;
        },
        else => return factor, // out-of-range easing: C++ switch falls through to linear
    }
}

// CubicEaseInterpolator::transform — calcBezier(solverT(factor), y1, y2),
// the factor-space ease used by both keyframe eval and SM transitions.
fn cubicEaseFactor(factor: f64, e: Ease) f64 {
    const tt = cubicSolverT(e.x1, e.x2, @floatCast(factor));
    const s = 1.0 - tt;
    return 3.0 * s * s * tt * @as(f64, e.y1) + 3.0 * s * tt * tt * @as(f64, e.y2) + tt * tt * tt;
}

// KeyframeInterpolator::transform(factor) — the mix-weight path used by
// StateTransition (state_machine_instance.cpp applies
// interpolator->transform(m_mix)). CubicValueInterpolator(138) asserts in
// C++ and returns factor; other unsupported types stay linear.
pub fn easeTransformFactor(factor: f64, e: Ease) f64 {
    return switch (e.itype) {
        174 => elasticTransform(factor, @as(f64, e.amp), @as(f64, e.period), e.easing),
        28 => cubicEaseFactor(factor, e),
        else => factor,
    };
}

fn cubicSolverT(x1: f32, x2: f32, x: f32) f32 {
    var vals: [11]f32 = undefined;
    for (0..11) |i| vals[i] = cubicBezierAt(@as(f32, @floatFromInt(i)) * 0.1, x1, x2);
    var cur: usize = 1;
    var intervalStart: f32 = 0;
    while (cur != 10 and vals[cur] <= x) : (cur += 1) intervalStart += 0.1;
    cur -= 1;
    const dist = (x - vals[cur]) / (vals[cur + 1] - vals[cur]);
    var guess = intervalStart + dist * 0.1;
    if (cubicSlopeAt(guess, x1, x2) >= 0.001) {
        for (0..4) |_| {
            const slope = cubicSlopeAt(guess, x1, x2);
            if (slope == 0) return guess;
            guess -= (cubicBezierAt(guess, x1, x2) - x) / slope;
        }
        return guess;
    }
    if (cubicSlopeAt(guess, x1, x2) == 0) return guess;
    var aB = intervalStart + 0.1;
    var currentT: f32 = guess;
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        currentT = intervalStart + (aB - intervalStart) / 2.0;
        const currentX = cubicBezierAt(currentT, x1, x2) - x;
        if (currentX > 0) aB = currentT else intervalStart = currentT;
        if (@abs(currentX) <= 0.0000001) break;
    }
    return currentT;
}

fn isKfCluster(tk: u64, tn: ?[:0]const u8) bool {
    if (tk == 25 or tk == 26 or tk == 446 or tk == 447) return true;
    if (tn) |n| return std.mem.startsWith(u8, n, "KeyFrame");
    return false;
}

// Extract keyframe tracks from the flat stream. Resolves cubic ease
// (interpolatorId -> CubicValueInterpolator(138)/CubicEase(28), an offset off
// the owning animation's artboard) at extraction time, so the baked tracks are
// self-contained data.
pub fn extractTracks(allocator: std.mem.Allocator, dec: *const Decoded) []KfTrack {
    const n = dec.objects.len;
    const claims = buildObjectClaims(allocator, dec);
    if (claims.artboard.len == 0) return &.{};
    const artboard = claims.artboard;
    const owner = claims.owner;
    var claimMap = claims.claimMap;
    defer claimMap.deinit();

    const TrackKey = struct { ab: i64, slot: u64, key: u16, owner: i64 };
    var map = std.AutoHashMap(TrackKey, std.ArrayList(KfKey)).init(allocator);
    defer {
        var it = map.valueIterator();
        while (it.next()) |v| v.deinit(allocator);
        map.deinit();
    }
    var trkAb: i64 = -1;
    var curSlot: u64 = 0;
    var curKey: u16 = 0;
    var curOwner: i64 = -1;

    for (dec.objects, 0..) |*o, i| {
        if (propByKeyK(o.props, 51)) |v| {
            curSlot = switch (v) { .uint => |u| u, else => 0 };
            curKey = 0;
            curOwner = owner[i];
            trkAb = if (curOwner >= 0) artboard[@intCast(curOwner)] else -1;
            continue;
        }
        if (propByKeyK(o.props, 53)) |v| {
            curKey = @intCast(switch (v) { .uint => |u| u, else => 0 });
            continue;
        }
        // Type-keyed acceptance (was: prop-presence). Covers every concrete
        // KeyFrame* class — a keyframe carrying only prop68 (interpolationType,
        // e.g. jellyfish noHover opacity->0 pins) has frame=0/value=0 by default
        // and is accepted here without needing prop 67/70 present.
        const is_value_kf = switch (o.type_key) { 29, 30, 37, 50, 84, 142, 450, 1067 => true, else => false };
        if (!is_value_kf) continue;
        const frame = propUK(o.props, 67, 0);
        const interp: u8 = if (o.type_key == 1067 or (o.type_key == 450 and !interpolatesUint(curKey)))
            0
        else
            @intCast(propUK(o.props, 68, 0));
        const has_iid = propByKeyK(o.props, 69) != null;
        const iid = propUK(o.props, 69, 0);
        // KeyFrameBool stores true in 181 and omits the default false.
        const value: f64 = if (o.type_key == 450)
            @floatFromInt(propUK(o.props, 631, 0))
        else if (o.type_key == 1067)
            if (propByKeyK(o.props, 1068)) |v| @floatFromInt(v.sint) else 0
        else if (propByKeyK(o.props, 70)) |v| switch (v) {
            .dbl => |x| x, else => 0,
        } else if (propByKeyK(o.props, 122)) |v| switch (v) {
            .uint => |x| @floatFromInt(x), .dbl => |x| x, else => 0,
        } else if (propByKeyK(o.props, 181)) |v| switch (v) {
            .boolean => |b| if (b) 1 else 0,
            .uint => |x| @floatFromInt(x),
            .dbl => |x| x,
            else => 0,
        } else 0;
        const fps: f64 = if (curOwner >= 0 and curOwner < n) blk: {
            const ao = &dec.objects[@intCast(curOwner)];
            break :blk if (propByKeyK(ao.props, 56)) |fv| switch (fv) { .uint => |u| @floatFromInt(u), .dbl => |d| d, else => 60 } else 60;
        } else 60;
        const ticks: f64 = @as(f64, @floatFromInt(frame)) * 30.0 / fps;
        var ease: ?Ease = null;
        if (has_iid and curOwner >= 0) {
            const abIdx = artboard[@intCast(curOwner)];
            if (abIdx >= 0) {
                // interpolatorId indexes the artboard's m_Objects (claimant
                // stream order), NOT the file object array — abIdx+iid lands
                // on unrelated objects whenever non-claimants interleave.
                if (claimMap.get(.{ .ab = abIdx, .slot = @intCast(iid) })) |ioIdx| {
                    const io = &dec.objects[ioIdx];
                    ease = easeFromInterpolatorObj(io);
                    const dbg = std.posix.getenv("SPIKE3_DEBUG_TRACKS") != null;
                    if (dbg) std.debug.print("    IIDDBG frame={d} iid={d} ioIdx={d} iotype={d} interp={d}\n", .{ frame, iid, ioIdx, io.type_key, interp });
                    if (ease == null) std.debug.print("rive_core: UNSUPPORTED interpolator itype={d} (obj {d}, interpolatorId {d}) — keyframe falls back to linear\n", .{ io.type_key, ioIdx, iid });
                } else if (std.posix.getenv("SPIKE3_DEBUG_TRACKS") != null) std.debug.print("    IIDDBG frame={d} iid={d} ab={d} UNRESOLVED\n", .{ frame, iid, abIdx });
            }
        }
        const gop = map.getOrPut(.{ .ab = trkAb, .slot = curSlot, .key = curKey, .owner = curOwner }) catch continue;
        if (!gop.found_existing) gop.value_ptr.* = std.ArrayList(KfKey).empty;
        gop.value_ptr.append(allocator, .{ .frame = ticks, .value = value, .interp = interp, .ease = ease }) catch {};
    }

    var out = std.ArrayList(KfTrack).empty;
    var kit = map.iterator();
    while (kit.next()) |entry| {
        const keys = entry.value_ptr; // in-place: toOwnedSlice resets THIS list
        if (keys.items.len == 0) continue;
        // insertion sort by frame (tiny n)
        for (keys.items, 0..) |*a, ai| {
            var j = ai;
            while (j > 0 and keys.items[j - 1].frame > a.frame) : (j -= 1) {
                const tmp = keys.items[j - 1]; keys.items[j - 1] = keys.items[j]; keys.items[j] = tmp;
            }
        }
        // timing from the owning animation
        const animIdx = entry.key_ptr.owner;
        var speed: f64 = 1.0;
        var loop: u8 = 1;
        var quantize_fps: f64 = 0;
        var wStart: f64 = 0.0;
        var wSpan: f64 = 0.0;
        var duration = keys.items[keys.items.len - 1].frame;
        if (animIdx >= 0 and animIdx < n) {
            const ao = &dec.objects[@intCast(animIdx)];
            quantize_fps = quantizeFps(ao.props);
            speed = propFK(ao.props, 58, 1.0);
            loop = @intCast(propUK(ao.props, 59, 0));
            // rive-cpp LinearAnimationInstance: m_time starts at
            // startTime()=workStart/fps (enableWorkArea) else 0 and loops
            // wrap frames into [workStart,workEnd] (or [0,duration]).
            // Keyframe lookup is at absolute file-frame seconds, so the
            // work-area offset must shift the eval clock or pre-work-area
            // tracks wrongly hold their first key.
            const afps: f64 = if (propByKeyK(ao.props, 56)) |fv| switch (fv) { .uint => |u| @floatFromInt(u), .dbl => |d| d, else => 60 } else 60;
            const duration_frames: f64 = if (propByKeyK(ao.props, 57)) |fv| switch (fv) { .uint => |u| @floatFromInt(u), .dbl => |d| d, else => 60 } else 60;
            if (afps > 0) duration = duration_frames * 30.0 / afps;
            const wa = if (propByKeyK(ao.props, 62)) |fv| switch (fv) { .boolean => |b| b, else => false } else false;
            const numProp = struct {
                fn get(props: []const Prop, key: u16) f64 {
                    if (propByKeyK(props, key)) |v| return switch (v) { .uint => |u| @floatFromInt(u), .dbl => |d| d, else => 0 };
                    return 0;
                }
            }.get;
            if (wa) {
                const ws = numProp(ao.props, 60);
                const we = numProp(ao.props, 61);
                if (we > ws and afps > 0) {
                    wStart = ws * 30.0 / afps;
                    wSpan = (we - ws) * 30.0 / afps;
                }
            }
        }
        out.append(allocator, .{ .ab = entry.key_ptr.ab, .obj_slot = entry.key_ptr.slot, .prop_key = entry.key_ptr.key, .keys = keys.toOwnedSlice(allocator) catch keys.items, .speed = speed, .loop = loop, .duration = duration, .start = wStart, .span = wSpan, .quantize_fps = quantize_fps, .owner = animIdx }) catch {};
    }
    return out.toOwnedSlice(allocator) catch &.{};
}

// CoreRegistry::isInterpolatableUint opts in color channels and additive
// amounts. Other uint properties represent discrete modes, masks or IDs.
fn interpolatesUint(property: u16) bool {
    return switch (property) {
        118, 136, 210, 218, 450, 452 => true,
        else => false,
    };
}

// Generic evaluator over a baked track. clock is in ticks (30/sec).
pub fn evalKf(track: *const KfTrack, clock: f64) f64 {
    const value = evalScalar(track, clock);
    return if (interpolatesUint(track.prop_key)) @round(@max(0, value)) else value;
}

fn evalScalar(track: *const KfTrack, clock: f64) f64 {
    const ks = track.keys;
    if (ks.len == 0) return 0;
    // apply speed, then loop/clamp into the work range
    var t = clock * track.speed;
    if (track.span > 0) {
        // work-area semantics (rive-cpp LinearAnimationInstance): absolute
        // time = start + elapsed; loops wrap elapsed into [0,span).
        switch (track.loop) {
            0 => t = track.start + @min(@max(t, 0.0), track.span), // oneShot clamp
            1 => { // loop wrap — direction-aware like the duration path
                if (track.speed < 0) {
                    t = track.start + track.span - posModF64(clock * (-track.speed), track.span);
                } else {
                    t = track.start + posModF64(t, track.span);
                }
            },
            2 => { // pingPong
                const ph = posModF64(t, 2.0 * track.span);
                t = track.start + (if (ph <= track.span) ph else 2.0 * track.span - ph);
            },
            else => { t = track.start + t; },
        }
    } else if (track.duration > 0) {
        switch (track.loop) {
            0 => t = @min(@max(t, 0.0), track.duration), // oneShot clamp
            1 => { // loop wrap — rive Loop::loop is direction-aware: negative
                // speed wraps to end-remainder (mirrored), not posMod(t).
                if (track.speed < 0) {
                    t = track.duration - posModF64(clock * (-track.speed), track.duration);
                } else {
                    t = posModF64(t, track.duration);
                }
            },
            2 => { // pingPong
                const ph = posModF64(t, 2.0 * track.duration);
                t = if (ph <= track.duration) ph else 2.0 * track.duration - ph;
            },
            else => {},
        }
    }
    // LinearAnimation::apply samples whole authored frames after looping.
    // Keep the state machine clock continuous for transitions and mixing.
    if (track.quantize_fps > 0) {
        t = @floor(t * track.quantize_fps / 30.0) * 30.0 / track.quantize_fps;
    }
    if (t <= ks[0].frame) return ks[0].value;
    if (t >= ks[ks.len - 1].frame) return ks[ks.len - 1].value;
    var lo: usize = 0;
    var hi: usize = ks.len - 1;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (ks[mid].frame <= t) lo = mid else hi = mid;
    }
    const t0 = ks[lo]; const t1 = ks[hi];
    const span = t1.frame - t0.frame;
    if (span <= 0) return t1.value;
    if (t0.interp == 0) return t0.value; // hold
    const u = (t - t0.frame) / span;
    if (t0.ease) |e| {
        if (e.itype == 174) {
            // ElasticInterpolator: transform the linear factor directly
            // (rive-cpp ElasticEase — no bezier solver).
            const s = elasticTransform(u, @as(f64, e.amp), @as(f64, e.period), e.easing);
            return t0.value + (t1.value - t0.value) * s;
        }
        const tt = cubicSolverT(e.x1, e.x2, @floatCast(u));
        if (e.itype == 28) {
            // CubicEaseInterpolator: eased factor -> lerp values.
            const s = 1.0 - tt;
            const by = 3.0 * s * s * tt * @as(f64, e.y1) + 3.0 * s * tt * tt * @as(f64, e.y2) + tt * tt * tt;
            return t0.value + (t1.value - t0.value) * by;
        }
        // CubicValueInterpolator(138): value-space cubic through
        // {from, ease.y1, ease.y2, to} evaluated at solverT.
        const a = t1.value + 3.0 * (@as(f64, e.y1) - @as(f64, e.y2)) - t0.value;
        const b = 3.0 * (@as(f64, e.y2) - 2.0 * @as(f64, e.y1) + t0.value);
        const c = 3.0 * (@as(f64, e.y1) - t0.value);
        return ((a * tt + b) * tt + c) * tt + t0.value;
    }
    return t0.value + (t1.value - t0.value) * u; // linear
}

fn posModF64(x: f64, m: f64) f64 {
    if (m <= 0) return x;
    const r = @mod(x, m);
    return if (r < 0) r + m else r;
}

// ---- state-machine inputs (the typed setter schema) -----------------------
// The parentless StateMachine stream: a StateMachine(53) is followed by its
// StateMachineInput children — StateMachineBool(59) / StateMachineNumber(56) /
// StateMachineTrigger(58) — each named by StateMachineComponent.name (prop 138).
// The typed Scene surface (set.<name> for bool/number, fire.<name> for trigger)
// is derived from these.
pub const SmInput = struct {
    sm_idx: i64, // owning StateMachine object index
    name: []const u8,
    kind: u8, // 0 = bool(59), 1 = number(56), 2 = trigger(58)
    value: f64, // authored default: bool as 0/1, number as scalar, trigger 0
};

// ArtboardInstance::defaultScene and component lists select a local
// state-machine ordinal (prop 236), falling back to the first machine on this board.
pub fn smForArtboard(dec: *const Decoded, ab_idx: usize) ?usize {
    if (ab_idx >= dec.objects.len or dec.objects[ab_idx].type_key != 1) return null;
    const wanted = propUK(dec.objects[ab_idx].props, 236, 0);
    var first: ?usize = null;
    var ordinal: usize = 0;
    for (dec.objects[ab_idx + 1 ..], ab_idx + 1..) |o, i| {
        if (o.type_key == 1) break;
        if (o.type_key != 53) continue;
        if (ordinal == wanted) return i;
        if (first == null) first = i;
        ordinal += 1;
    }
    return first;
}

// All StateMachine objects belonging to an artboard (stream-order association,
// same rule as smForArtboard). Files can carry several SMs per artboard —
// cdo_host has two "State Machine 1" objects; only the first was modeled.
pub fn smForArtboardAll(allocator: std.mem.Allocator, dec: *const Decoded, ab_idx: usize) []usize {
    var out = std.ArrayList(usize).empty;
    var curAb: i64 = -1;
    for (dec.objects, 0..) |*o, i| {
        if (o.type_key == 1) curAb = @intCast(i);
        if (o.type_key == 53 and curAb == @as(i64, @intCast(ab_idx))) out.append(allocator, i) catch {};
    }
    return out.toOwnedSlice(allocator) catch &.{};
}

pub fn extractSmInputs(allocator: std.mem.Allocator, dec: *const Decoded, sm_idx: usize) []SmInput {
    var out = std.ArrayList(SmInput).empty;
    for (dec.objects[sm_idx + 1 ..]) |*o| {
        if (o.type_key == 53) break; // next SM — done
        const kind: u8 = if (o.type_key == 59) 0 else if (o.type_key == 56) 1 else if (o.type_key == 58) 2 else continue;
        const nm = if (propByKeyK(o.props, 138)) |v| switch (v) { .bytes => |s| s, else => "" } else if (propByKeyK(o.props, 4)) |v| switch (v) { .bytes => |s| s, else => "" } else "";
        if (nm.len == 0) continue;
        const val: f64 = if (kind == 1) propFK(o.props, 140, 0.0) else if (kind == 0) blk: {
            if (propByKeyK(o.props, 141)) |v| break :blk switch (v) { .boolean => |b| if (b) 1.0 else 0.0, .uint => |u| @floatFromInt(u), else => 0.0 };
            break :blk 0.0;
        } else 0.0;
        out.append(allocator, .{ .sm_idx = @intCast(sm_idx), .name = nm, .kind = kind, .value = val }) catch {};
    }
    return out.toOwnedSlice(allocator) catch &.{};
}

// ---- state-machine graph (the input-driven scene evaluator) --------------
// Classic predicates are grouped by transition, in import order. The VM and
// artboard conditions remain separate and must also pass before consumption.
pub const ClassicCondition = struct {
    input: usize,
    kind: enum { boolean, number, trigger },
    op: u8,
    value: f64,

    pub fn matches(self: ClassicCondition, v: f64) bool {
        return switch (self.kind) {
            .trigger => v != 0,
            .boolean => (self.op == 0 and v != 0) or (self.op == 1 and v == 0),
            .number => switch (self.op) {
                0 => v == self.value,
                1 => v != self.value,
                2 => v <= self.value,
                3 => v >= self.value,
                4 => v < self.value,
                5 => v > self.value,
                else => false,
            },
        };
    }
};

pub fn classicAllowed(conditions: []const ClassicCondition, used: []const bool, scene: anytype, get: *const fn (@TypeOf(scene), i64) f64) bool {
    for (conditions) |c| {
        // The reference accepts missing inputs for forward compatibility.
        if (c.input >= used.len) continue;
        if (c.kind == .trigger and used[c.input]) return false;
        if (!c.matches(get(scene, @intCast(c.input)))) return false;
    }
    return true;
}

pub fn consumeClassic(conditions: []const ClassicCondition, used: []bool) void {
    for (conditions) |c| {
        if (c.kind == .trigger and c.input < used.len) used[c.input] = true;
    }
}

pub const SmListener = struct { event: i64, key: u64, val: f64 };

// One listener can match several pointer types. Its ordered actions run once
// per event even if two types match or multiple descendant shapes are hit.
pub const ListenerAction = struct {
    kind: enum { fire, boolean, number, event, binding },
    input: u64,
    nested: u64,
    value: f64,
};
pub const SmInputListener = struct {
    target: u64,
    event: ?u64 = null,
    capture: bool,
    stop: bool,
    masks: [3]u16 = @splat(0),
    actions: []const ListenerAction = &.{},

    fn add(self: *SmInputListener, kind: u64, button: u64) void {
        switch (kind) {
            0, 1, 4 => for (&self.masks) |*mask| {
                mask.* |= @as(u16, 1) << @intCast(kind);
            },
            2, 3, 6, 9, 10, 12 => if (button < self.masks.len) {
                self.masks[@intCast(button)] |= @as(u16, 1) << @intCast(kind);
            },
            else => {},
        }
    }
};
const absentId = std.math.maxInt(u64);

fn pointerListeners(a: std.mem.Allocator, dec: *const Decoded, sm: usize) ![]SmInputListener {
    var result: std.ArrayList(SmInputListener) = .empty;
    var i = sm + 1;
    while (i < dec.objects.len) {
        const o = dec.objects[i];
        if (o.type_key == 1 or o.type_key == 53) break;
        i += 1;
        if (o.type_key != 114 and o.type_key != 654) continue;
        var l = SmInputListener{ .target = propUK(o.props, 224, absentId), .capture = propUK(o.props, 535, 0) == 1, .stop = propUK(o.props, 1137, 0) & 1 != 0 };
        if (o.type_key == 114) {
            const kind = propUK(o.props, 225, 0);
            l.add(kind, 0);
            if (kind == 5) l.event = propUK(o.props, 399, absentId);
        }
        var actions: std.ArrayList(ListenerAction) = .empty;
        while (i < dec.objects.len) : (i += 1) {
            const item = dec.objects[i];
            const p = item.props;
            switch (item.type_key) {
                1, 53, 114, 654 => break,
                659 => l.event = propUK(p, 962, absentId),
                658, 155 => l.add(propUK(p, 965, 0), propUK(p, 468, 0)),
                487 => if (propUK(p,453,0)==0) {
                    var j=i;
                    while(j>sm+1 and dec.objects[j-1].type_key==447) j-=1;
                    if(j<i and j>sm+1) try actions.append(a,.{.kind=.binding,.input=j-1,.nested=absentId,.value=0});
                },
                115, 117, 118, 168 => try actions.append(a, .{
                    .kind = switch (item.type_key) {
                        115 => .fire,
                        117 => .boolean,
                        118 => .number,
                        else => .event,
                    },
                    .input = propUK(p, if (item.type_key == 168) 389 else 227, absentId),
                    .nested = propUK(p, 400, absentId),
                    .value = switch (item.type_key) {
                        117 => @floatFromInt(propUK(p, 228, 1)),
                        118 => propFK(p, 229, 0),
                        else => 0,
                    },
                }),
                else => {},
            }
        }
        if (l.target == absentId or (l.event == null and (l.masks[0] | l.masks[1] | l.masks[2]) == 0)) {
            actions.deinit(a);
            continue;
        }
        l.actions = try actions.toOwnedSlice(a);
        try result.append(a, l);
    }
    return result.toOwnedSlice(a);
}

pub const PointerKind = enum(u4) { exit = 1, down = 2, up = 3, move = 4 };
pub const PointerGroup = struct {
    masks: [3]u16,
    capture: bool,
    stop: bool,
    path: []const usize = &.{},
    blocks: bool = false,
    // Indices of capture listeners whose target encloses this group.
    scopes: []const usize,
    // Opaque targets higher in the stack, excluding a capture's contents.
    blockers: []const usize,
    paths: []const struct { transform: ?usize = null, points: []const [2]f32 },

    fn contains(g: PointerGroup, scene: anytype, world: anytype, px: f64, py: f64) bool {
        for (g.paths) |path| {
            const poly = path.points;
            var x = px;
            var y = py;
            if (path.transform) |idx| {
                const m = world(scene, idx);
                const det = m[0] * m[3] - m[1] * m[2];
                if (@abs(det) < 1e-12) continue;
                x = ((px - m[4]) * m[3] - (py - m[5]) * m[2]) / det;
                y = ((py - m[5]) * m[0] - (px - m[4]) * m[1]) / det;
            }
            if (poly.len < 3) continue;
            var j = poly.len - 1;
            var inside = false;
            for (poly, 0..) |p, i| {
                const q = poly[j];
                const dx = @as(f64, q[0]) - p[0];
                const dy = @as(f64, q[1]) - p[1];
                const cross = (x - p[0]) * dy - (y - p[1]) * dx;
                const scale = @max(1.0, @sqrt(dx * dx + dy * dy));
                if (@abs(cross) <= 1e-7 * scale and x >= @min(@as(f64, p[0]), @as(f64, q[0])) - 1e-7 and x <= @max(@as(f64, p[0]), @as(f64, q[0])) + 1e-7 and y >= @min(@as(f64, p[1]), @as(f64, q[1])) - 1e-7 and y <= @max(@as(f64, p[1]), @as(f64, q[1])) + 1e-7) return true;
                if ((p[1] > y) != (q[1] > y) and x < (@as(f64, q[0]) - p[0]) * (y - p[1]) / (@as(f64, q[1]) - p[1]) + p[0]) inside = !inside;
                j = i;
            }
            if (inside) return true;
        }
        return false;
    }
};
pub const PointerEvent = struct { machine: usize, id: u64 };

fn pointerPathAbove(a: []const usize, b: []const usize) bool {
    for (a[0..@min(a.len, b.len)], b[0..@min(a.len, b.len)]) |x, y| {
        if (x != y) return x < y;
    }
    return a.len > b.len;
}

fn pointerPathStartsWith(path: []const usize, prefix: []const usize) bool {
    return path.len >= prefix.len and std.mem.eql(usize, path[0..prefix.len], prefix);
}

fn pointerGroupLess(groups: []const PointerGroup, ai: usize, bi: usize) bool {
    const a = groups[ai];
    const b = groups[bi];
    if (a.capture != b.capture) return a.capture;
    if (a.capture) return a.path.len < b.path.len;
    return pointerPathAbove(a.path, b.path);
}

pub fn recomputePointerGroups(groups: []PointerGroup, order: []usize, scope_storage: []usize, blocker_storage: []usize) void {
    std.debug.assert(order.len == groups.len);
    std.debug.assert(scope_storage.len >= groups.len * groups.len);
    std.debug.assert(blocker_storage.len >= groups.len * groups.len);
    for (order, 0..) |*slot, i| slot.* = i;
    var i: usize = 1;
    while (i < order.len) : (i += 1) {
        var j = i;
        while (j > 0 and pointerGroupLess(groups, order[j], order[j - 1])) : (j -= 1) {
            const tmp = order[j];
            order[j] = order[j - 1];
            order[j - 1] = tmp;
        }
    }
    for (groups, 0..) |*group, gi| {
        var scope_count: usize = 0;
        var blocker_count: usize = 0;
        const scope_base = gi * groups.len;
        const blocker_base = gi * groups.len;
        for (groups, 0..) |other, oi| {
            if (other.capture and other.stop and (!group.capture or group.path.len > other.path.len) and pointerPathStartsWith(group.path, other.path)) {
                scope_storage[scope_base + scope_count] = oi;
                scope_count += 1;
            }
            if (other.blocks and pointerPathAbove(other.path, group.path) and !(group.capture and pointerPathStartsWith(other.path, group.path))) {
                blocker_storage[blocker_base + blocker_count] = oi;
                blocker_count += 1;
            }
        }
        group.scopes = scope_storage[scope_base .. scope_base + scope_count];
        group.blockers = blocker_storage[blocker_base .. blocker_base + blocker_count];
    }
}

const Gesture = struct { hover: bool = false, pressed: ?u8 = null, claims: u8 = 0 };

// The compiled scene has no allocator. Keep per-pointer state local to the
// scene, sized by emitted listener count. Exit releases the pointer slot.
pub fn PointerState(comptime n: usize) type {
    return struct {
        const Lane = struct { id: ?i64 = null, gesture: [n]Gesture = @splat(.{}) };
        lanes: [if (n == 0) 0 else 16]Lane = @splat(.{}),

        pub fn cancelPresses(self: *@This(), id: i64) void {
            if (n == 0) return;
            for (&self.lanes) |*lane| {
                if (lane.id != id) continue;
                for (&lane.gesture) |*gesture| {
                    gesture.pressed = null;
                    gesture.claims = 0;
                }
                return;
            }
        }

        pub fn send(self: *@This(), groups: []const PointerGroup, order: []const usize, scene: anytype, visible: *const fn (@TypeOf(scene), usize) bool, world: *const fn (@TypeOf(scene), usize) [6]f64, perform: *const fn (@TypeOf(scene), usize) void, kind: PointerKind, x: f64, y: f64, id: i64, button: u8) bool {
            if (n == 0 or button >= 3) return false;
            var free: ?*Lane = null;
            const lane = for (&self.lanes) |*l| {
                if (l.id == id) break l;
                if (l.id == null and free == null) free = l;
            } else free orelse return false;
            lane.id = id;
            const bit = @as(u8, 1) << @intCast(button);
            if (kind == .down) for (&lane.gesture) |*g| {
                g.claims &= ~bit;
            };
            var hits: [n]bool = undefined;
            for (groups, 0..) |g, i| hits[i] = kind != .exit and visible(scene, i) and g.contains(scene, world, x, y);
            var any = false;
            var event = kind;
            while (true) {
                groupsLoop: for (order) |i| {
                    const g = groups[i];
                    for (g.scopes) |j| if (lane.gesture[j].claims != 0) continue :groupsLoop;
                    const state = &lane.gesture[i];
                    var inside = hits[i];
                    for (g.blockers) |j| if (hits[j]) {
                        inside = false;
                        break;
                    };
                    const mask = g.masks[button];
                    var fire = state.hover != inside and (mask & @as(u16, if (inside) 1 else 2)) != 0;
                    state.hover = inside;
                    if (inside) {
                        any = true;
                        if (event == .down) {
                            if (state.pressed == null) state.pressed = @intCast(button);
                            // Press listeners include down/up/click and drag variants.
                            if (g.capture and g.stop and mask & 0x164c != 0) state.claims |= bit;
                        }
                        if (event == .up and state.pressed == button and mask & 64 != 0) fire = true;
                        if (mask & (@as(u16, 1) << @intFromEnum(event)) != 0) fire = true;
                    }
                    if (event == .up or (event == .down and !inside)) {
                        if (state.pressed == button) state.pressed = null;
                    }
                    if (fire) perform(scene, i);
                }
                // A claimed release is invisible to the subtree. Reconcile
                // hover afterwards by sending the same move as the runtime.
                if (event != .up) break;
                var released = false;
                for (&lane.gesture) |*g| if (g.claims & bit != 0) {
                    g.claims &= ~bit;
                    released = true;
                };
                if (!released) break;
                event = .move;
            }
            if (kind == .exit) lane.* = .{};
            return any;
        }
    };
}

pub const SmGraph = struct {
    pub fn conditions(self: *const SmGraph, i: usize) []const ClassicCondition {
        return self.classic[self.classic_offsets[i]..self.classic_offsets[i + 1]];
    }

    anims: []i64, // anim_id per state slot (-1 = entry/exit/any)
    state_direct: []u8, // 1 when the state slot is BlendStateDirect
    t_from: []i64, // transition source slot (-1 = any-state)
    t_to: []i64, // transition target slot
    classic: []const ClassicCondition,
    classic_offsets: []const usize, // one per transition plus the end sentinel

    t_flags: []u8, // StateTransition.flags (bit1 DurationIsPercentage, bit2 EnableExitTime, bit5 EnableEarlyExit)
    t_exit: []f64, // StateTransition.exitTime (prop 160; % of anim dur or ms)
    t_dur: []f64, // StateTransition.duration/mixTime (prop 158; ms or % of anim dur)
    // Per-transition ViewModel-condition verdict (482 clusters): 1 = the
    // condition evaluates true against the file's static VM defaults, 0 =
    // false OR unevaluable (fail-closed — an unevaluated condition must
    // never fire, matching rive-cpp's missing-comparator->false), -1 = the
    // transition carries no VM condition. AND-ed with classic predicates in the tick.
    t_vmc: []i64,
    // Runtime ViewModel-write machinery (echo's weather cycle): transitions
    // can fire named events (type-169 StateMachineFireEvent, prop392) which
    // dispatch listeners (114+474+447-with-DataBindFlags.Direction) that
    // write VM instance values component->VM. VM conditions therefore must
    // evaluate LIVE against sm_vm, not baked constants.
    t_fire: []i64, // per-transition fired eventId (-1 = none)
    listeners: []SmListener, // eventId -> VM value write
    input_listeners: []SmInputListener, // hit-dispatched input writes
    // Per-condition VM specs (AND-ed per transition in stream order):
    // key = vmId<<32|propId (or ~0 sentinel = unevaluable -> always false),
    // cmp = comparator literal as f64, op = 482 opValue.
    vmc_ti: []i64,
    vmc_key: []u64,
    vmc_cmp: []f64,
    vmc_op: []u8,
    // Property comparisons keep both typed paths. The ordinary key remains
    // invalid until a child instance can resolve its list and parent scope.
    vmc_pair: []?VmPropertyPair,
    // Per-condition VM-TRIGGER specs (503+505 clusters): key = vmId<<32|propId
    // of the ViewModelInstanceTrigger. AND-ed per transition with vmc specs —
    // a transition fires only while the trigger's pend mark is set (one
    // advance after the matching vm:name@t schedule entry).
    vmt_ti: []i64,
    vmt_key: []u64,
    // Per-condition artboard-property specs (497 TransitionArtboardCondition
    // clusters: 497 op + 496 propertyType + 484 number value), AND-ed per
    // transition in stream order. prop = ArtboardProperty (0 width,
    // 1 height, 2 ratio; 0xFF = unevaluable -> never fires), op =
    // TransitionConditionOp, val = comparator literal. Evaluated against
    // the SM's artboard layoutWidth/layoutHeight at emission.
    abc_ti: []i64,
    abc_prop: []u8,
    abc_op: []u8,
    abc_val: []f64,
    // Layered SMs (echo: 12 StateMachineLayers run concurrently — rive-cpp
    // keeps per-layer current state). state_layer/t_layer tag each slot;
    // entry_layers/entry_slots give each layer's entry state slot.
    layers: i64,
    state_layer: []i64,
    t_layer: []i64,
    entry_layers: []i64,
    entry_slots: []i64,
    // Per-transition interpolator (StateTransition.interpolatorId, prop 350)
    // resolved through the artboard's m_Objects claim list — same indexing
    // as keyframe interpolatorId. null = linear mix (no interpolator set or
    // unsupported type; unsupported prints a loud diagnostic at extraction).
    t_ease: []?Ease,
};


// ---- ViewModel-condition resolution (type-482 clusters) ------------------
// A 482 TransitionViewModelCondition is followed in the object stream by its
// component cluster: a bindable property (472 bool / 473 number / 474 enum),
// a DataBindContext (447: prop588 sourcePathIds varints, prop586 propertyKey,
// prop660 converterId), a property comparator (479) and a value comparator
// (481 bool prop647 / 484 number prop652 / 485 enum prop653). The condition
// compares the VM property at sourcePathIds [instanceIdx, propId] against the
// literal. VM instance values are static file defaults (ViewModelInstanceValue
// objects: 432 enum prop560, 442 number prop575, 444 viewmodel prop577,
// 449 bool prop593; prop554 = viewModelPropertyId), grouped under their
// ViewModelInstance (437) in stream order.
const VmInstVal = struct { kind: u8, ival: i64, fval: f64 }; // kind: 0 bool,1 num,2 enum

fn vmInstanceValues(dec: *const Decoded, allocator: std.mem.Allocator) ?std.AutoHashMap(u64, VmInstVal) {
    var map = std.AutoHashMap(u64, VmInstVal).init(allocator);
    // path[0] is the ViewModelInstance's viewModelId (prop566), NOT a stream
    // index — rive-cpp tryGetViewModelProperty matches instance->viewModelId()
    // == path[0] across all instances (data_context.cpp:297).
    var curVmId: u64 = std.math.maxInt(u64);
    for (dec.objects) |*o| {
        const tk = o.type_key;
        if (tk == 53) break; // next SM — VM defs live before SMs anyway
        if (tk == 437) { curVmId = propUK(o.props, 566, std.math.maxInt(u64)); continue; }
        if (tk == 435) continue;
        if (curVmId == std.math.maxInt(u64)) continue;
        // value objects carry prop554 (viewModelPropertyId); stop a run at
        // the next 437 (handled above) — other types are ignored.
        const pid = propUK(o.props, 554, std.math.maxInt(u64));
        if (pid == std.math.maxInt(u64)) continue;
        const key = (curVmId << 32) | pid;
        if (o.type_key == 449) {
            // .riv omits default-valued props: absent prop593 = false.
            const bv = if (propByKeyK(o.props, 593)) |b| switch (b) { .boolean => |x| x, else => false } else false;
            map.put(key, .{ .kind = 0, .ival = if (bv) 1 else 0, .fval = 0 }) catch return null;
        } else if (o.type_key == 442) {
            const v = propFK(o.props, 575, 0.0);
            map.put(key, .{ .kind = 1, .ival = 0, .fval = v }) catch return null;
        } else if (o.type_key == 432) {
            const v = propUK(o.props, 560, 0);
            map.put(key, .{ .kind = 2, .ival = @intCast(v), .fval = 0 }) catch return null;
        } else if (o.type_key == 444) {
            map.put(key, .{ .kind = 3, .ival = 0, .fval = 0 }) catch return null;
        } else if (o.type_key == 501) {
            // ViewModelInstanceTrigger — presence-only: trigger conditions
            // (503 BindablePropertyTrigger + 505 TriggerComparator) need a
            // sm_vm slot so a vm.fire schedule can mark it pending; the
            // stored value is never read.
            map.put(key, .{ .kind = 4, .ival = 0, .fval = 0 }) catch return null;
        }
    }
    return map;
}

// Resolve one 482 cluster to a constant verdict. bindT is the bindable type
// (472/473/474), pathV the decoded sourcePathIds, cmpT the value-comparator
// type (481/484/485), and opV the 482 opValue (default 0 = equal).
fn evalVmCondition(vm: *const std.AutoHashMap(u64, VmInstVal), bindT: i64, pathV: []const u32, cmpT: i64, cmpI: i64, cmpF: f64, opV: u64) i64 {
    if (pathV.len != 2) return 0; // only flat [instance, property] paths resolve
    const wantKind: u8 = switch (bindT) { 472 => 0, 473 => 1, 474 => 2, else => return 0 };
    const key = (@as(u64, pathV[0]) << 32) | pathV[1];
    const vv = vm.get(key) orelse return 0;
    if (vv.kind != wantKind) return 0;
    const op: u8 = @intCast(@min(opV, 5));
    var res = false;
    switch (wantKind) {
        0 => { // bool
            const lv: i64 = vv.ival;
            const rv: i64 = switch (cmpT) { 481 => cmpI, else => return 0 };
            res = switch (op) {
                0 => lv == rv,
                1 => lv != rv,
                2 => lv <= rv,
                3 => lv >= rv,
                4 => lv < rv,
                5 => lv > rv,
                else => false,
            };
        },
        1 => { // number
            const rv: f64 = switch (cmpT) { 484 => cmpF, else => return 0 };
            const lv = vv.fval;
            res = switch (op) {
                0 => lv == rv,
                1 => lv != rv,
                2 => lv <= rv,
                3 => lv >= rv,
                4 => lv < rv,
                else => lv > rv,
            };
        },
        2 => { // enum — both sides are value indices
            const rv: i64 = switch (cmpT) { 485 => cmpI, else => return 0 };
            const lv = vv.ival;
            res = switch (op) {
                0 => lv == rv,
                1 => lv != rv,
                2 => lv <= rv,
                3 => lv >= rv,
                4 => lv < rv,
                else => lv > rv,
            };
        },
        else => return 0,
    }
    return if (res) 1 else 0;
}

pub const VmOperand = struct { bind: i64, vm: u32, prop: u32 };
pub const VmPropertyPair = struct { lhs: VmOperand, rhs: VmOperand };
const VmcSpec = struct { ti: i64, key: u64, cmp: f64, op: u8, pair: ?VmPropertyPair = null };
const VmtSpec = struct { ti: i64, key: u64 };
const AbcSpec = struct { ti: i64, prop: u8, op: u8, val: f64 };

// File-wide VM value table for runtime sm_vm: sorted (vmId<<32|propId) keys
// + initial values as f64 (bool/enum as their int value, number as fval).
pub const VmTable = struct { keys: []u64, vals: []f64 };
pub fn vmValueTable(allocator: std.mem.Allocator, dec: *const Decoded) ?VmTable {
    const m = vmInstanceValues(dec, allocator) orelse return null;
    const Pair = struct { k: u64, v: f64 };
    var pairs = allocator.alloc(Pair, m.count()) catch return null;
    var i: usize = 0;
    var it = m.iterator();
    while (it.next()) |e| {
        pairs[i] = .{ .k = e.key_ptr.*, .v = switch (e.value_ptr.kind) {
            0 => @floatFromInt(e.value_ptr.ival),
            1 => e.value_ptr.fval,
            2 => @floatFromInt(e.value_ptr.ival),
            else => 0,
        } };
        i += 1;
    }
    std.sort.pdq(Pair, pairs, {}, struct {
        fn lt(_: void, a: Pair, b: Pair) bool { return a.k < b.k; }
    }.lt);
    var keys = allocator.alloc(u64, pairs.len) catch return null;
    var vals = allocator.alloc(f64, pairs.len) catch return null;
    for (pairs, 0..) |p, j| { keys[j] = p.k; vals[j] = p.v; }
    return .{ .keys = keys, .vals = vals };
}

pub fn extractSm(allocator: std.mem.Allocator, dec: *const Decoded, sm_idx: usize) ?SmGraph {
    const sm = sm_idx;

    var anims = std.ArrayList(i64).empty;
    var state_direct = std.ArrayList(u8).empty;
    var t_from = std.ArrayList(i64).empty;
    var t_to = std.ArrayList(i64).empty;
    var classic = std.ArrayList(ClassicCondition).empty;
    var offsets = std.ArrayList(usize).empty;
    var t_flags = std.ArrayList(u8).empty;
    var t_exit = std.ArrayList(f64).empty;
    var t_dur = std.ArrayList(f64).empty;
    var t_ease = std.ArrayList(?Ease).empty;
    var claimsLazy: ?ObjectClaims = null;
    defer if (claimsLazy) |*c| c.claimMap.deinit();
    var state_layer = std.ArrayList(i64).empty;
    var t_layer = std.ArrayList(i64).empty;
    var entry_layers = std.ArrayList(i64).empty;
    var entry_slots = std.ArrayList(i64).empty;
    var t_vmc = std.ArrayList(i64).empty;
    var t_fire = std.ArrayList(i64).empty;
    var listeners = std.ArrayList(SmListener).empty;
    // VM-condition cluster state (482 + bindable + 447 + 479 + value comp)
    var vmcActive = false;
    var vmcBindT: i64 = -1;
    var vmcOp: u64 = 0;
    var vmcCmpT: i64 = -1;
    var vmcCmpI: i64 = 0;
    var vmcCmpF: f64 = 0.0;
    var vmcPath = std.ArrayList(u32).empty;
    var vmcRhs = std.ArrayList(u32).empty;
    var vmcRhsT: i64 = -1;
    var propertyCount: usize = 0;
    var vmcSpecs = std.ArrayList(VmcSpec).empty;
    var vmtSpecs = std.ArrayList(VmtSpec).empty;
    // Artboard-condition cluster state (497 + 496 property comparator + 484 value)
    var abcSpecs = std.ArrayList(AbcSpec).empty;
    var abcActive = false;
    var abcProp: u64 = 0;
    var abcPropSet = false;
    var abcOp: u64 = 0;
    var abcVal: f64 = 0;
    var abcValSet = false;
    // listener cluster state: 114 (event listener) -> 474 (value) -> 447 (flags&1 path)
    var lisPending = false;
    var lisEvent: i64 = -1;
    var lisVal: f64 = 0;
    var lisKey: u64 = 0;
    var lisHasPath = false;
    var vmVals: ?std.AutoHashMap(u64, VmInstVal) = null;
    var vmValsInit = false;
    const recordSpec = struct {
        fn f(ti: i64, key: u64, cmp: f64, op: u8, list: *std.ArrayList(VmcSpec), alloc: std.mem.Allocator) void {
            list.append(alloc, .{ .ti = ti, .key = key, .cmp = cmp, .op = op }) catch {};
        }
    }.f;
    var slot: i64 = -1;
    var curIsAny = false;
    var curStateSlot: i64 = -1;
    var lastTo: i64 = -1;
    var curLayer: i64 = -1;

    for (dec.objects[sm + 1 ..], sm + 1..) |*o, i| {
        const tk = o.type_key;
        if (tk == 53) break; // next SM — done
        // A structural SM object ends any pending VM-condition cluster:
        // resolve it into the last transition's t_vmc slot (AND semantics).
        if (vmcActive and (tk == 57 or tk == 61 or tk == 62 or tk == 63 or tk == 64 or tk == 65)) {
            const ti = @as(i64, @intCast(t_to.items.len)) - 1;
            if (vmcBindT == 503) {
                // VM-trigger condition (503 BindablePropertyTrigger + 505
                // TransitionValueTriggerComparator — the only trigger
                // comparison that exists: "this trigger fired"). Runtime
                // spec, not a static verdict; t_vmc stays 0 (never true at
                // rest). Mismatched pair -> fail-closed sentinel.
                if (ti >= 0) {
                    t_vmc.items[@intCast(ti)] = 0;
                    if (vmcCmpT == 505 and vmcPath.items.len == 2) {
                        const key = (@as(u64, vmcPath.items[0]) << 32) | vmcPath.items[1];
                        vmtSpecs.append(allocator, .{ .ti = ti, .key = key }) catch {};
                    } else {
                        recordSpec(ti, std.math.maxInt(u64), 0, 0, &vmcSpecs, allocator);
                    }
                }
            } else if (vmcBindT >= 0 and vmcCmpT >= 0 and vmcPath.items.len == 2) {
                if (!vmValsInit) { vmVals = vmInstanceValues(dec, allocator); vmValsInit = true; }
                if (vmVals) |*m| {
                    const r = evalVmCondition(m, vmcBindT, vmcPath.items, vmcCmpT, vmcCmpI, vmcCmpF, vmcOp);
                    if (ti >= 0) {
                        t_vmc.items[@intCast(ti)] = if (t_vmc.items[@intCast(ti)] != 0) r else 0;
                        const key = (@as(u64, vmcPath.items[0]) << 32) | vmcPath.items[1];
                        const cmp: f64 = if (vmcCmpT == 484) vmcCmpF else @floatFromInt(vmcCmpI);
                        recordSpec(ti, key, cmp, @intCast(vmcOp), &vmcSpecs, allocator);
                    }
                } else if (ti >= 0) {
                    t_vmc.items[@intCast(ti)] = 0;
                    recordSpec(ti, std.math.maxInt(u64), 0, 0, &vmcSpecs, allocator);
                }
            } else if (ti >= 0) {
                t_vmc.items[@intCast(ti)] = 0; // incomplete cluster -> never fires
                recordSpec(ti, std.math.maxInt(u64), 0, 0, &vmcSpecs, allocator);
            }
            vmcActive = false; vmcBindT = -1; vmcCmpT = -1;
            vmcPath.clearRetainingCapacity();
        }
        // Same structural end for an artboard-condition cluster: resolve into
        // the last transition's spec list (AND semantics across clusters).
        // Incomplete cluster -> prop 0xFF sentinel -> never fires (fail-closed,
        // matching the vmc rule).
        if (abcActive and (tk == 57 or tk == 61 or tk == 62 or tk == 63 or tk == 64 or tk == 65)) {
            const ti = @as(i64, @intCast(t_to.items.len)) - 1;
            if (ti >= 0) {
                if (abcPropSet and abcValSet) {
                    abcSpecs.append(allocator, .{ .ti = ti, .prop = @intCast(abcProp), .op = @intCast(abcOp), .val = abcVal }) catch {};
                } else {
                    abcSpecs.append(allocator, .{ .ti = ti, .prop = 0xFF, .op = 0, .val = 0 }) catch {};
                }
            }
            abcActive = false; abcPropSet = false; abcValSet = false;
        }
        switch (tk) {
            57 => { curLayer += 1; curIsAny = false; curStateSlot = -1; continue; }, // StateMachineLayer
            62 => { // AnyState
                if (curLayer < 0) continue;
                slot += 1;
                curStateSlot = slot;
                curIsAny = true;
                state_layer.append(allocator, curLayer) catch {};
                anims.append(allocator, -1) catch {};
                state_direct.append(allocator, 0) catch {};
            },
            63 => { // EntryState
                if (curLayer < 0) continue;
                slot += 1;
                curStateSlot = slot;
                curIsAny = false;
                state_layer.append(allocator, curLayer) catch {};
                anims.append(allocator, -1) catch {};
                state_direct.append(allocator, 0) catch {};
                entry_layers.append(allocator, curLayer) catch {};
                entry_slots.append(allocator, slot) catch {};
            },
            64 => { // ExitState
                if (curLayer < 0) continue;
                slot += 1;
                curStateSlot = slot;
                curIsAny = false;
                state_layer.append(allocator, curLayer) catch {};
                anims.append(allocator, -1) catch {};
                state_direct.append(allocator, 0) catch {};
            },
            61, 73 => { // AnimationState / BlendStateDirect
                if (curLayer < 0) continue;
                slot += 1;
                curStateSlot = slot;
                curIsAny = false;
                state_layer.append(allocator, curLayer) catch {};
                // .riv omits default-valued props: an AnimationState with no
                // prop149 has NO animation — absent must map to -1, not the
                // propUK default 0 (which would alias animation ordinal 0,
                // e.g. echo L10 spuriously playing MoonClearSky-Kids).
                const aid: i64 = if (tk == 61) (if (propByKeyK(o.props, 149)) |pv| switch (pv) {
                    .uint => |u| @intCast(u),
                    else => -1,
                } else -1) else blk: {
                    const oi = (@intFromPtr(o) - @intFromPtr(dec.objects.ptr)) / @sizeOf(@TypeOf(dec.objects[0]));
                    var first: i64 = -1;
                    var direct: i64 = -1;
                    var j = oi + 1;
                    while (j < dec.objects.len) : (j += 1) {
                        const bt = dec.objects[j].type_key;
                        if (bt == 53 or bt == 57 or bt == 61 or bt == 62 or bt == 63 or bt == 64 or bt == 65 or bt == 72 or bt == 73 or bt == 76 or bt == 527 or bt == 528) break;
                        if (bt != 77) continue;
                        const ba: i64 = @intCast(propUK(dec.objects[j].props, 165, 0));
                        if (first < 0) first = ba;
                        if (propUK(dec.objects[j].props, 298, 0) == 1 and direct < 0) direct = ba;
                    }
                    break :blk if (direct >= 0) direct else first;
                };
                anims.append(allocator, aid) catch {};
                state_direct.append(allocator, if (tk == 73) 1 else 0) catch {};
            },
            72, 76, 527, 528 => { // BlendState / BlendState1DInput / BlendState1D(+VM)
                if (curLayer < 0) continue;
                slot += 1;
                curStateSlot = slot;
                curIsAny = false;
                state_layer.append(allocator, curLayer) catch {};
                // BlendState1DInput's animations are the BlendAnimation1D(75)
                // children that follow it in stream order (transitions and
                // conditions may interleave); bind the first as the state's
                // representative animation so sm_anim/mask reflect the bound
                // set. The full weighted set is composed separately by
                // blend1DContribs (spike3), which keys contributions off this
                // same stream-order slot space — the two must agree or
                // sm_state never matches the contrib's state id.
                var aid: i64 = -1;
                if (tk == 76) {
                    const oi = (@intFromPtr(o) - @intFromPtr(dec.objects.ptr)) / @sizeOf(@TypeOf(dec.objects[0]));
                    var j = oi + 1;
                    while (j < dec.objects.len) : (j += 1) {
                        const bt = dec.objects[j].type_key;
                        if (bt == 53 or bt == 57 or bt == 61 or bt == 62 or bt == 63 or bt == 64 or bt == 72 or bt == 73 or bt == 74 or bt == 76 or bt == 77 or bt == 527 or bt == 528) break;
                        if (bt != 75) continue;
                        aid = @intCast(propUK(dec.objects[j].props, 165, 0));
                        break;
                    }
                }
                anims.append(allocator, aid) catch {};
                state_direct.append(allocator, 0) catch {};
            },
            65, 78 => { // StateTransition / BlendStateTransition
                if (curLayer < 0) continue;
                lastTo = @intCast(propUK(o.props, 151, 0));
                t_from.append(allocator, if (curIsAny) -1 else curStateSlot) catch {};
                t_to.append(allocator, lastTo) catch {};
                t_layer.append(allocator, curLayer) catch {};
                offsets.append(allocator, classic.items.len) catch return null;
                t_flags.append(allocator, @intCast(propUK(o.props, 152, 0))) catch {};
                t_exit.append(allocator, @floatFromInt(propUK(o.props, 160, 100))) catch {};
                t_dur.append(allocator, @floatFromInt(propUK(o.props, 158, 0))) catch {};
                t_vmc.append(allocator, -1) catch {};
                t_fire.append(allocator, -1) catch {};
                // StateTransition.interpolatorId (prop 350) indexes the SM's
                // owning artboard m_Objects — resolve through the claim list,
                // same as keyframe interpolatorId (prop 69).
                var te: ?Ease = null;
                if (propByKeyK(o.props, 350)) |pv| {
                    const iid = switch (pv) { .uint => |u| u, else => 0 };
                    const abIdx = owningArtboardIdx(dec, @intCast(i));
                    if (abIdx >= 0) {
                        if (claimsLazy == null) claimsLazy = buildObjectClaims(allocator, dec);
                        const cl = claimsLazy.?;
                        if (cl.claimMap.get(.{ .ab = abIdx, .slot = @intCast(iid) })) |ioIdx| {
                            const io = &dec.objects[ioIdx];
                            te = easeFromInterpolatorObj(io);
                            if (te == null) std.debug.print("rive_core: UNSUPPORTED transition interpolator itype={d} (obj {d}, interpolatorId {d}) — SM mix falls back to linear\n", .{ io.type_key, ioIdx, iid });
                        } else std.debug.print("rive_core: UNRESOLVED transition interpolatorId={d} ab={d}\n", .{ iid, abIdx });
                    }
                }
                t_ease.append(allocator, te) catch {};
            },
            482 => { // TransitionViewModelCondition — start a cluster
                if (curLayer < 0) continue;
                vmcActive = true; vmcBindT = -1; vmcOp = propUK(o.props, 650, 0);
                vmcRhs.clearRetainingCapacity();
                vmcRhsT = -1;
                propertyCount = 0;
                vmcCmpT = -1; vmcCmpI = 0; vmcCmpF = 0; vmcPath.clearRetainingCapacity();
                continue;
            },
            497 => { // TransitionArtboardCondition — start a cluster
                if (curLayer < 0) continue;
                // A second 497 before the first resolved: flush the pending
                // one (complete -> spec, incomplete -> never-fire sentinel).
                if (abcActive) {
                    const ti = @as(i64, @intCast(t_to.items.len)) - 1;
                    if (ti >= 0) {
                        if (abcPropSet and abcValSet) {
                            abcSpecs.append(allocator, .{ .ti = ti, .prop = @intCast(abcProp), .op = @intCast(abcOp), .val = abcVal }) catch {};
                        } else {
                            abcSpecs.append(allocator, .{ .ti = ti, .prop = 0xFF, .op = 0, .val = 0 }) catch {};
                        }
                    }
                }
                abcActive = true; abcOp = propUK(o.props, 650, 0);
                abcProp = 0; abcPropSet = false; abcVal = 0; abcValSet = false;
                continue;
            },
            496 => { // TransitionPropertyArtboardComparator — propertyType prop677
                if (abcActive and !abcPropSet) { abcProp = propUK(o.props, 677, 0); abcPropSet = true; }
                continue;
            },
            472, 473, 474, 503, 567 => {
                if (vmcActive) {
                    if (propertyCount == 1) vmcRhsT = @intCast(tk)
                    else if (vmcBindT < 0) vmcBindT = @intCast(tk);
                }
                if (lisPending and !vmcActive and tk == 474) {
                    if (propByKeyK(o.props, 637)) |pv| lisVal = switch (pv) { .uint => |u| @floatFromInt(u), .dbl => |d| d, else => 0 };
                }
                continue;
            },
            169 => { // StateMachineFireEvent — fires on the last transition
                if (t_fire.items.len > 0) t_fire.items[t_fire.items.len - 1] = @intCast(propUK(o.props, 392, 0));
                continue;
            },
            114 => { // StateMachineListenerSingle — start listener cluster
                lisPending = true; lisEvent = @intCast(propUK(o.props, 399, 0));
                lisVal = 0; lisKey = 0; lisHasPath = false;
                continue;
            },
            447 => { // DataBindContext — flags&1 = component->VM write
                if (vmcActive) {
                    if (propByKeyK(o.props, 588)) |pv| {
                        switch (pv) {
                            .bytes => |bb| {
                                var bi: usize = 0;
                                const path = if (propertyCount == 1) &vmcRhs else &vmcPath;
                                while (bi < bb.len and path.items.len < 8) {
                                    var sh: u6 = 0; var val: u32 = 0;
                                    while (bi < bb.len) {
                                        const b = bb[bi];
                                        bi += 1;
                                        val |= @as(u32, b & 0x7f) << @intCast(sh);
                                        if (b & 0x80 == 0) break;
                                        sh += 7;
                                    }
                                    path.append(allocator, val) catch {};
                                }
                            },
                            else => {},
                        }
                    }
                }
                if (lisPending) {
                    const fl = propUK(o.props, 587, 0);
                    if ((fl & 1) != 0 and vmcPath.items.len == 0) {
                        // listener path — decode prop588 varints into lisKey
                        if (propByKeyK(o.props, 588)) |pv| {
                            switch (pv) {
                            .bytes => |bb| {
                                var p0: u64 = 0; var p1: u64 = 0; var idx: usize = 0; var have: usize = 0;
                                while (idx < bb.len and have < 2) {
                                    var sh: u6 = 0; var val: u64 = 0;
                                    while (idx < bb.len) {
                                        const b = bb[idx]; idx += 1;
                                        val |= @as(u64, b & 0x7f) << @intCast(sh);
                                        if (b & 0x80 == 0) break;
                                        sh += 7;
                                    }
                                    if (have == 0) p0 = val else p1 = val;
                                    have += 1;
                                }
                                if (have == 2) { lisKey = (p0 << 32) | p1; lisHasPath = true; }
                            },
                            else => {},
                            }
                        }
                    }
                }
                continue;
            },
            479 => {
                if (!vmcActive) continue;
                propertyCount += 1;
                if (propertyCount == 2 and vmcBindT >= 0 and vmcRhsT >= 0 and
                    vmcPath.items.len == 2 and vmcRhs.items.len == 2 and t_to.items.len > 0)
                {
                    const ti = t_to.items.len - 1;
                    t_vmc.items[ti] = 0; // needs the live instance
                    vmcSpecs.append(allocator, .{
                        .ti = @intCast(ti), .key = std.math.maxInt(u64), .cmp = 0, .op = @intCast(vmcOp),
                        .pair = .{
                            .lhs = .{ .bind = vmcBindT, .vm = vmcPath.items[0], .prop = vmcPath.items[1] },
                            .rhs = .{ .bind = vmcRhsT, .vm = vmcRhs.items[0], .prop = vmcRhs.items[1] },
                        },
                    }) catch return null;
                    vmcActive = false;
                    vmcPath.clearRetainingCapacity();
                }
                continue;
            },
            481, 484, 485, 505 => { // value comparators (505 = trigger self-compare)
                if (abcActive and !abcValSet and tk == 484) { abcVal = propFK(o.props, 652, 0.0); abcValSet = true; }
                if (vmcActive and vmcCmpT < 0) {
                    vmcCmpT = @intCast(tk);
                    switch (tk) {
                        481 => { // bool value prop647
                            if (propByKeyK(o.props, 647)) |pv| {
                                vmcCmpI = switch (pv) { .boolean => |b| if (b) 1 else 0, else => 0 };
                            }
                        },
                        484 => { vmcCmpF = propFK(o.props, 652, 0.0); },
                        485 => { vmcCmpI = @intCast(propUK(o.props, 653, 0)); },
                        else => {},
                    }
                }
                continue;
            },
            487 => { // ListenerViewModelChange — closes a listener cluster
                if (lisPending and lisHasPath and lisEvent >= 0) {
                    listeners.append(allocator, .{ .event = lisEvent, .key = lisKey, .val = lisVal }) catch {};
                }
                lisPending = false; lisHasPath = false;
                continue;
            },
            71, 70, 68 => { // conditions (bool/number/trigger)
                if (curLayer < 0 or offsets.items.len == 0) continue;
                classic.append(allocator, .{
                    .input = @intCast(propUK(o.props, 155, 0)),
                    .kind = switch (tk) { 68 => .trigger, 70 => .number, else => .boolean },
                    .op = @intCast(propUK(o.props, 156, 0)),
                    .value = propFK(o.props, 157, 0),
                }) catch return null;
            },
            else => {},
        }
    }

    offsets.append(allocator, classic.items.len) catch return null;
    // finalize a trailing VM cluster
    if (vmcActive and t_vmc.items.len > 0) {
        const ti = @as(i64, @intCast(t_to.items.len)) - 1;
        if (vmcBindT == 503) {
            if (ti >= 0) {
                t_vmc.items[@intCast(ti)] = 0;
                if (vmcCmpT == 505 and vmcPath.items.len == 2) {
                    const key = (@as(u64, vmcPath.items[0]) << 32) | vmcPath.items[1];
                    vmtSpecs.append(allocator, .{ .ti = ti, .key = key }) catch {};
                } else {
                    recordSpec(ti, std.math.maxInt(u64), 0, 0, &vmcSpecs, allocator);
                }
            }
        } else if (vmcBindT >= 0 and vmcCmpT >= 0 and vmcPath.items.len == 2) {
            if (!vmValsInit) { vmVals = vmInstanceValues(dec, allocator); vmValsInit = true; }
            if (vmVals) |*m| {
                const r = evalVmCondition(m, vmcBindT, vmcPath.items, vmcCmpT, vmcCmpI, vmcCmpF, vmcOp);
                t_vmc.items[@intCast(ti)] = if (t_vmc.items[@intCast(ti)] == 0) 0 else r;
                const key = (@as(u64, vmcPath.items[0]) << 32) | vmcPath.items[1];
                const cmp: f64 = if (vmcCmpT == 484) vmcCmpF else @floatFromInt(vmcCmpI);
                recordSpec(ti, key, cmp, @intCast(vmcOp), &vmcSpecs, allocator);
            } else {
                t_vmc.items[@intCast(ti)] = 0;
                recordSpec(ti, std.math.maxInt(u64), 0, 0, &vmcSpecs, allocator);
            }
        } else {
            t_vmc.items[@intCast(ti)] = 0;
            recordSpec(ti, std.math.maxInt(u64), 0, 0, &vmcSpecs, allocator);
        }
    }
    // finalize a trailing artboard-condition cluster
    if (abcActive and t_to.items.len > 0) {
        const ti = @as(i64, @intCast(t_to.items.len)) - 1;
        if (abcPropSet and abcValSet) {
            abcSpecs.append(allocator, .{ .ti = ti, .prop = @intCast(abcProp), .op = @intCast(abcOp), .val = abcVal }) catch {};
        } else {
            abcSpecs.append(allocator, .{ .ti = ti, .prop = 0xFF, .op = 0, .val = 0 }) catch {};
        }
    }
    var abcTi = allocator.alloc(i64, abcSpecs.items.len) catch return null;
    var abcPropA = allocator.alloc(u8, abcSpecs.items.len) catch return null;
    var abcOpA = allocator.alloc(u8, abcSpecs.items.len) catch return null;
    var abcValA = allocator.alloc(f64, abcSpecs.items.len) catch return null;
    for (abcSpecs.items, 0..) |sp, si| {
        abcTi[si] = sp.ti; abcPropA[si] = sp.prop; abcOpA[si] = sp.op; abcValA[si] = sp.val;
    }
    var vmcTi = allocator.alloc(i64, vmcSpecs.items.len) catch return null;
    var vmcKey = allocator.alloc(u64, vmcSpecs.items.len) catch return null;
    var vmcCmp = allocator.alloc(f64, vmcSpecs.items.len) catch return null;
    var vmcOpA = allocator.alloc(u8, vmcSpecs.items.len) catch return null;
    const vmcPair = allocator.alloc(?VmPropertyPair, vmcSpecs.items.len) catch return null;
    for (vmcSpecs.items, 0..) |sp, si| {
        vmcTi[si] = sp.ti; vmcKey[si] = sp.key; vmcCmp[si] = sp.cmp; vmcOpA[si] = sp.op; vmcPair[si] = sp.pair;
    }
    var vmtTi = allocator.alloc(i64, vmtSpecs.items.len) catch return null;
    var vmtKey = allocator.alloc(u64, vmtSpecs.items.len) catch return null;
    for (vmtSpecs.items, 0..) |sp, si| {
        vmtTi[si] = sp.ti; vmtKey[si] = sp.key;
    }
    if (anims.items.len == 0 or curLayer < 0) return null;
    // prop151 is the target state's index WITHIN its layer (per-layer
    // ordinal over that layer's state objects, Any/Entry/Exit included) —
    // NOT a global slot. Remap to global slots via each layer's base.
    {
        var bases = std.AutoHashMap(i64, i64).init(allocator);
        for (state_layer.items, 0..) |sl, si| {
            if (!bases.contains(sl)) bases.put(sl, @intCast(si)) catch {};
        }
        for (t_to.items, t_layer.items) |*tv, tl| {
            if (bases.get(tl)) |base| tv.* = base + tv.*;
        }
    }
    return .{
        .anims = anims.toOwnedSlice(allocator) catch return null,
        .state_direct = state_direct.toOwnedSlice(allocator) catch return null,
        .layers = curLayer + 1,
        .state_layer = state_layer.toOwnedSlice(allocator) catch return null,
        .t_layer = t_layer.toOwnedSlice(allocator) catch return null,
        .entry_layers = entry_layers.toOwnedSlice(allocator) catch return null,
        .entry_slots = entry_slots.toOwnedSlice(allocator) catch return null,
        .t_from = t_from.toOwnedSlice(allocator) catch return null,
        .t_to = t_to.toOwnedSlice(allocator) catch return null,
        .classic = classic.toOwnedSlice(allocator) catch return null,
        .classic_offsets = offsets.toOwnedSlice(allocator) catch return null,
        .t_flags = t_flags.toOwnedSlice(allocator) catch return null,
        .t_exit = t_exit.toOwnedSlice(allocator) catch return null,
        .t_dur = t_dur.toOwnedSlice(allocator) catch return null,
        .t_ease = t_ease.toOwnedSlice(allocator) catch return null,
        .t_vmc = t_vmc.toOwnedSlice(allocator) catch return null,
        .t_fire = t_fire.toOwnedSlice(allocator) catch return null,
        .input_listeners = pointerListeners(allocator, dec, sm_idx) catch return null,
        .listeners = listeners.toOwnedSlice(allocator) catch return null,
        .vmc_ti = vmcTi,
        .vmc_key = vmcKey,
        .vmc_cmp = vmcCmp,
        .vmc_op = vmcOpA,
        .vmc_pair = vmcPair,
        .vmt_ti = vmtTi,
        .vmt_key = vmtKey,
        .abc_ti = abcTi,
        .abc_prop = abcPropA,
        .abc_op = abcOpA,
        .abc_val = abcValA,
    };
}

/// Per occurrence of a flex-mounted child. The child advances against the
/// previous solve. A resize dirties the background for the next advance,
/// which rebuilds it from the then-current bounds (even at zero elapsed time).
pub const MountedLayout = struct {
    solved: [2]f64,
    path: ?[2]f64 = null,

    pub fn reflow(self: *MountedLayout, rect: [4]f64) void {
        const size = [2]f64{ rect[2], rect[3] };
        if (self.path == null or !std.mem.eql(f64, &self.path.?, &self.solved)) {
            self.path = size;
        }
        self.solved = size;
    }

    pub fn background(self: *const MountedLayout, rect: [4]f64) [4]f64 {
        const size = self.path orelse return rect;
        return .{ rect[0], rect[1], size[0], size[1] };
    }
};

test "mounted background refresh follows pending resize, not presentation count" {
    var child = MountedLayout{ .solved = .{ 608, 391 } };
    child.reflow(.{ 0, 0, 0, 0 });
    child.reflow(.{ 957, 0, 26, 500 });
    try std.testing.expectEqual([4]f64{ 957, 0, 0, 0 }, child.background(.{ 957, 0, 26, 500 }));
    var held = child;
    held.reflow(.{ 957, 0, 26, 500 });
    try std.testing.expectEqual([2]f64{ 26, 500 }, held.path.?);
    child.reflow(.{ 700, 0, 283, 500 });
    child.reflow(.{ 675, 0, 308, 500 });
    try std.testing.expect(child.solved[0] > 300 and child.path.?[0] < 300);
    child.reflow(.{ 720, 0, 263, 500 });
    try std.testing.expectEqual([2]f64{ 263, 500 }, child.path.?);
    try std.testing.expectEqual([2]f64{ 26, 500 }, held.solved);
}

test "quantized playback holds authored poses without retiming continuous tracks" {
    var keys = [_]KfKey{
        .{ .frame = 0, .value = 0, .interp = 1, .ease = null },
        .{ .frame = 30, .value = 300, .interp = 1, .ease = null },
    };
    var track = KfTrack{
        .ab = 0, .obj_slot = 0, .prop_key = 13, .keys = &keys,
        .speed = 1, .loop = 0, .duration = 30,
    };
    try std.testing.expectEqual(@as(f64, 50), evalKf(&track, 5));
    track.quantize_fps = quantizeFps(&.{
        .{ .key = 56, .name = "fps", .field = 0, .value = .{ .uint = 5 } },
        .{ .key = 376, .name = "quantize", .field = 4, .value = .{ .boolean = true } },
    });
    try std.testing.expectEqual(@as(f64, 0), evalKf(&track, 5.999));
    try std.testing.expectEqual(@as(f64, 60), evalKf(&track, 6));
    try std.testing.expectEqual(@as(f64, 60), evalKf(&track, 11));
    track.speed = 2;
    track.loop = 1;
    track.start = 6;
    track.span = 12;
    try std.testing.expectEqual(@as(f64, 120), evalKf(&track, 3));
    try std.testing.expectEqual(@as(f64, 60), evalKf(&track, 6));
}

test "uint tracks read omitted zero and explicit 631, hold enums and round channels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const bytes = try std.fs.cwd().readFileAlloc(alloc, "rive-cpp/tests/unit_tests/assets/additive_blendmode_test.riv", 1024 * 1024);
    const dec = decode(alloc, bytes) orelse return error.Decode;
    // Drive the same serialized keys through the additive, color and
    // discrete text properties used by keyframe_uint_interpolation_test.cpp.
    var header: ?*Prop = null;
    for (dec.objects) |o| {
        if (o.type_key != 26) continue;
        for (o.props) |*prop| {
            if (prop.key == 53 and prop.value.uint == 450) header = prop;
        }
    }
    const property = header orelse return error.NoProperty;
    for ([_]u16{ 450, 452, 118, 136, 210, 218, 1027 }) |key| {
        property.value.uint = key;
        for (extractTracks(alloc, &dec)) |tr| {
            if (tr.prop_key != key) continue;
            try std.testing.expectEqual(0, evalKf(&tr, 0));
            try std.testing.expectEqual(255, evalKf(&tr, 30));
            if (key == 1027) {
                try std.testing.expectEqual(0, evalKf(&tr, 29));
            } else {
                try std.testing.expectEqual(9, evalKf(&tr, 1));
                try std.testing.expectEqual(128, evalKf(&tr, 15));
                tr.keys[1].value = 3;
                try std.testing.expectEqual(2, evalKf(&tr, 15));
            }
            break;
        } else return error.NoTrack;
    }
}

test "authored animation duration extends a track beyond its last key" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const bytes = try std.fs.cwd().readFileAlloc(alloc, "rive-cpp/tests/unit_tests/assets/fix_rectangle.riv", 1024 * 1024);
    const dec = decode(alloc, bytes) orelse return error.Decode;
    for (extractTracks(alloc, &dec)) |tr| {
        if (tr.obj_slot != 15 or tr.prop_key != 37) continue;
        try std.testing.expectEqual(@as(f64, 5), tr.keys[tr.keys.len - 1].frame);
        try std.testing.expectEqual(@as(f64, 10), tr.duration);
        return;
    }
    return error.NoTrack;
}

test "smForArtboard honors authored defaultStateMachineId ordinal and falls back to first" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const bytes = try std.fs.cwd().readFileAlloc(alloc, "rive-cpp/tests/unit_tests/assets/component_list_default_state_machine.riv", 1024 * 1024);
    const dec = decode(alloc, bytes) orelse return error.Decode;
    var checked: usize = 0;
    for (dec.artboards) |ab| {
        const all = smForArtboardAll(alloc, &dec, ab);
        if (all.len < 2) continue;
        const wanted = propUK(dec.objects[ab].props, 236, 0);
        const chosen = smForArtboard(&dec, ab) orelse return error.NoStateMachine;
        try std.testing.expectEqual(all[@min(wanted, all.len - 1)], chosen);
        checked += 1;
    }
    try std.testing.expect(checked > 0);
}

// In a linear Artboard::advance the mount samples child Components dirt
// before updating the child's opacity property. A clean child therefore
// keeps its last committed paints until the next eligible update pass.
pub fn MountOpacity(comptime count: usize) type {
    return struct {
        committed: f64 = 1,
        pending: bool = true, // first update after instantiation
        values: [count]f32 = @splat(0),

        pub fn advance(self: *@This(), host: f64, child: [count]f64) void {
            var flush = self.pending;
            for (&self.values, child) |*previous, sample| {
                const current: f32 = @floatCast(sample);
                flush = flush or current != previous.*;
                previous.* = current;
            }
            if (flush) self.committed = host;
            self.pending = self.committed != host;
        }
    };
}

test "nested opacity commits the newest value on incoming component dirt" {
    var a = MountOpacity(1){};
    var b = MountOpacity(1){};
    a.advance(0, .{0.5});
    b.advance(0.75, .{0.5});
    a.advance(0.1, .{0.5});
    try std.testing.expectEqual(@as(f64, 0), a.committed);
    a.advance(0.2, .{0.5});
    try std.testing.expectEqual(@as(f64, 0.2), a.committed);
    a.advance(0.3, .{0.6});
    try std.testing.expectEqual(@as(f64, 0.3), a.committed);
    a.advance(0.4, .{0.6});
    try std.testing.expectEqual(@as(f64, 0.3), a.committed);
    a.advance(0.4, .{0.6});
    try std.testing.expectEqual(@as(f64, 0.4), a.committed);
    try std.testing.expectEqual(@as(f64, 0.75), b.committed);
}

test "classic conditions keep transition boundaries and require every operand" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const get = struct {
        fn read(values: *[3]f64, i: i64) f64 {
            return values[@intCast(i)];
        }
    }.read;
    var values = [_]f64{ 0, 0, 0 };
    var used = [_]bool{false} ** 3;

    const bg = decode(a, try std.fs.cwd().readFileAlloc(a, "rive-cpp/tests/unit_tests/assets/background_measure.riv", 1 << 24)) orelse return error.Decode;
    const graph = extractSm(a, &bg, 59) orelse return error.NoMachine;
    // AnyState 65. With both inputs false, only 69 may fire. Checking
    // the final state misses a 66/69 cycle that reaches the iteration cap.
    try std.testing.expectEqualSlices(usize, &.{ 0, 2, 4, 5, 5 }, graph.classic_offsets);
    try std.testing.expect(!classicAllowed(graph.conditions(0), &used, &values, get));
    try std.testing.expect(classicAllowed(graph.conditions(1), &used, &values, get));
    values[0] = 1;
    try std.testing.expect(classicAllowed(graph.conditions(0), &used, &values, get));
    try std.testing.expect(!classicAllowed(graph.conditions(1), &used, &values, get));
    values[1] = 1;
    try std.testing.expect(!classicAllowed(graph.conditions(0), &used, &values, get));
    try std.testing.expect(classicAllowed(graph.conditions(2), &used, &values, get));
    try std.testing.expect(classicAllowed(graph.conditions(3), &used, &values, get));

    const joel = decode(a, try std.fs.cwd().readFileAlloc(a, "rive-cpp/tests/unit_tests/assets/joel_v3.riv", 1 << 24)) orelse return error.Decode;
    const machine = extractSm(a, &joel, 2618) orelse return error.NoMachine;
    const predicates = machine.conditions(24); // object 2698, walk == 0 and fire
    try std.testing.expectEqual(2, predicates.len);
    values[2] = 2;
    try std.testing.expect(!classicAllowed(predicates, &used, &values, get));
    values[2] = 0;
    try std.testing.expect(classicAllowed(predicates, &used, &values, get));
    consumeClassic(predicates, &used);
    try std.testing.expect(!classicAllowed(predicates, &used, &values, get));
    try std.testing.expectEqualSlices(bool, &.{ false, true, false }, &used);
}

test "a conjunction consumes all its triggers only on the selected layer" {
    const get = struct {
        fn read(values: *[3]f64, i: i64) f64 {
            return values[@intCast(i)];
        }
    }.read;
    const conditions = [_]ClassicCondition{
        .{ .kind = .trigger, .input = 0, .op = 0, .value = 0 },
        .{ .kind = .trigger, .input = 1, .op = 0, .value = 0 },
        .{ .kind = .number, .input = 2, .op = 5, .value = 80 },
    };
    var values = [_]f64{ 1, 1, 80 };
    var layer = [_]bool{false} ** 3;
    const other = layer;
    try std.testing.expect(!classicAllowed(&conditions, &layer, &values, get));
    values[2] = 81;
    try std.testing.expect(classicAllowed(&conditions, &layer, &values, get));
    consumeClassic(&conditions, &layer);
    try std.testing.expectEqualSlices(bool, &.{ true, true, false }, &layer);
    try std.testing.expect(classicAllowed(&conditions, &other, &values, get));
}

test "pointer changes retain action types, defaults, toggle and machine boundaries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const assets = "rive-cpp/tests/unit_tests/assets/";
    const clicks = decode(a, try std.fs.cwd().readFileAlloc(a, assets ++ "click_event.riv", 1 << 24)).?;
    const art1 = try pointerListeners(a, &clicks, 33);
    const art2 = try pointerListeners(a, &clicks, 73);
    try std.testing.expectEqual(1, art1.len);
    try std.testing.expectEqual(2, art2.len);
    try std.testing.expect(art1[0].actions[0].kind == .event);
    for (art2) |l| {
        try std.testing.expect(l.actions[0].kind == .boolean);
        try std.testing.expectEqual(2.0, l.actions[0].value);
    }
    const bullet = decode(a, try std.fs.cwd().readFileAlloc(a, assets ++ "bullet_man.riv", 1 << 24)).?;
    const hands = try pointerListeners(a, &bullet, 2552);
    try std.testing.expectEqual(3, hands.len);
    for (hands, 0..) |l, i| {
        try std.testing.expect(l.actions[0].kind == .fire);
        try std.testing.expectEqual(i, l.actions[0].input);
    }
    const sound = decode(a, try std.fs.cwd().readFileAlloc(a, assets ++ "sound.riv", 1 << 24)).?;
    const nums = try pointerListeners(a, &sound, 25);
    try std.testing.expectEqual(2, nums.len);
    for (nums, 0..) |l, i| {
        try std.testing.expect(l.actions[0].kind == .number);
        try std.testing.expectEqual(@as(f64, @floatFromInt(i)), l.actions[0].value);
    }
}

test "group click pairs by pointer and button, including overlap and cancellation" {
    const Probe = struct {
        count: usize = 0,
        fn action(s: *@This(), _: usize) void {
            s.count += 1;
        }
        fn world(_: *@This(), _: usize) [6]f64 {
            unreachable;
        }
        fn visible(_: *@This(), _: usize) bool {
            return true;
        }
    };
    var scene = Probe{};
    const square = [_][2]f32{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const other = [_][2]f32{ .{ 5, 0 }, .{ 15, 0 }, .{ 15, 10 }, .{ 5, 10 } };
    const g = PointerGroup{ .masks = .{ 64, 0, 0 }, .capture = false, .stop = false, .scopes = &.{}, .blockers = &.{}, .paths = &.{ .{ .points = &square }, .{ .points = &other } } };
    var p: PointerState(1) = .{};
    const Case = struct { kind: PointerKind, x: f64, id: i64 = 8, button: u8 = 0, count: usize };
    for ([_]Case{
        .{ .kind = .down, .x = 2, .count = 0 },
        .{ .kind = .up, .x = 12, .id = 9, .count = 0 },
        .{ .kind = .up, .x = 12, .button = 1, .count = 0 },
        .{ .kind = .up, .x = 12, .count = 1 },
        .{ .kind = .down, .x = 7, .count = 1 },
        .{ .kind = .up, .x = 7, .count = 2 },
        .{ .kind = .down, .x = 7, .count = 2 },
        .{ .kind = .exit, .x = 7, .count = 2 },
        .{ .kind = .up, .x = 7, .count = 2 },
    }) |e| {
        _ = p.send(&.{g}, &.{0}, &scene, Probe.visible, Probe.world, Probe.action, e.kind, e.x, 5, e.id, e.button);
        try std.testing.expectEqual(e.count, scene.count);
    }
}

test "capture observers pass the release, claims suppress only their subtree and reconcile hover" {
    const Probe = struct {
        fired: [3]usize = @splat(0),
        fn action(s: *@This(), i: usize) void {
            s.fired[i] += 1;
        }
        fn world(_: *@This(), _: usize) [6]f64 {
            unreachable;
        }
        fn visible(_: *@This(), _: usize) bool {
            return true;
        }
    };
    const shape = PointerGroup{ .masks = .{ 4, 0, 0 }, .capture = true, .stop = false, .scopes = &.{}, .blockers = &.{}, .paths = &.{.{ .points = &.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } } }} };
    for ([_]bool{ false, true }) |claim| {
        var groups = [_]PointerGroup{shape} ** 3;
        groups[0].stop = claim;
        for (groups[1..]) |*g| {
            g.capture = false;
            g.masks[0] = 8;
        }
        groups[1].scopes = &.{0};
        var p: PointerState(3) = .{};
        var scene = Probe{};
        for ([_]PointerKind{ .down, .up }) |kind| _ = p.send(&groups, &.{ 0, 1, 2 }, &scene, Probe.visible, Probe.world, Probe.action, kind, 5, 5, 0, 0);
        try std.testing.expectEqualSlices(usize, &.{ 1, if (claim) 0 else 1, 1 }, &scene.fired);
        _ = p.send(&groups, &.{ 0, 1, 2 }, &scene, Probe.visible, Probe.world, Probe.action, .up, 5, 5, 0, 0);
        try std.testing.expectEqual(if (claim) @as(usize, 1) else 2, scene.fired[1]);
    }
}

test "recomputed pointer groups order capture outer-to-inner and rebuild claims" {
    const square = [_][2]f32{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const leaf_path = [_]usize{ 5, 6, 7, 8 };
    const inner_path = [_]usize{ 5, 6, 7 };
    const outer_path = [_]usize{ 5, 6 };
    var groups = [_]PointerGroup{
        .{ .masks = .{ 4, 0, 0 }, .capture = false, .stop = false, .path = &leaf_path, .scopes = &.{}, .blockers = &.{}, .paths = &.{.{ .points = &square }} },
        .{ .masks = .{ 4, 0, 0 }, .capture = false, .stop = false, .path = &inner_path, .scopes = &.{}, .blockers = &.{}, .paths = &.{.{ .points = &square }} },
        .{ .masks = .{ 4, 0, 0 }, .capture = false, .stop = false, .path = &outer_path, .scopes = &.{}, .blockers = &.{}, .paths = &.{.{ .points = &square }} },
    };
    var order: [groups.len]usize = undefined;
    var scopes: [groups.len * groups.len]usize = undefined;
    var blockers: [groups.len * groups.len]usize = undefined;
    groups[1].capture = true;
    groups[1].stop = true;
    groups[2].capture = true;
    groups[2].stop = true;
    recomputePointerGroups(&groups, &order, &scopes, &blockers);
    try std.testing.expectEqualSlices(usize, &.{ 2, 1, 0 }, &order);
    try std.testing.expectEqualSlices(usize, &.{ 1, 2 }, groups[0].scopes);
    try std.testing.expectEqualSlices(usize, &.{2}, groups[1].scopes);
    try std.testing.expectEqualSlices(usize, &.{}, groups[2].scopes);
}
