"""R533: the R529 AppKit composition (R523/R524 AppKit EDA6C327 with NSColorSpace.o and NSImageSymbolGlyphs.o replaced) plus DarlingDisplay.o (matched font families kept per set of application fonts) NSView.o (layers a view delegates for are displayed through -drawInContext:) and NSPopUpButtonCell.o (subclasses overriding -drawTitleWithFrame:inView:/-drawImageWithFrame:inView: are drawn through them). R529 text: NSColorSpace.o (standard spaces are
shared singletons whose CGColorSpace is immortal) and NSImageSymbolGlyphs.o (five further substitute symbol drawings). Same recipe as r523/public-popup-title-contract/candidate/build.py:
byte-exact reproduction of the original object first, the 417-input link with one input changed, then the same
post-link fix. Exports, ObjC metadata, method implementations, class refs and dependencies must stay identical;
the only allowed difference is the listed new imports of the runtime functions the source now calls."""
from collections import Counter
import difflib, importlib.util, json, os, re, subprocess, sys
from pathlib import Path

sys.dont_write_bytecode = True
here = Path(__file__).resolve().parent
work = here.parents[1]
project = work.parent / 'outputs/LogicBridge'
root = work / 'appkit-build-3juw9mu_'
ak = root / 'src/darling-cocotron/AppKit'
src = work / 'r122/src/darling-cocotron'
cache = work / 'r271'
sdk = work / 'LBMacSDK'
shim = root / 'include/ApplicationServices'
zig = work / 'zig/ziglang/zig.exe'
base = work / 'r523/public-popup-title-contract/candidate'
UNITS = {
    'NSTrackingArea': ('D23CA10697DE8EDA5776E4B5FA6EB9B632A59284CFF83016ECD8572E325357D7', '5FF8BC1D7B0BD24966694470E5B6661E6C505507B0F6FBC54A2EB22A7BCD8020'),
    'NSImageSystemTemplates': ('9240DDFBEA05501CEA9884629EF16716111BB309E3295D4D084B229F8152673F', 'D52E45ED8D5CC199BA6020A39E3451F526764FBFB25206A7EA5897625B77460A'),
         'NSMenu.subproj_NSMenuWindow': ('BC646CF3B656FC171DAD3168CAC633DFE6A3767B08D1D60673A187E3C07ED263', 'F666D111BBBC7770C21AF4751DACF8917D299EE733C24DCD426779B056945E7D'),
         'NSMenu.subproj_NSMenuView': ('34D246FA8808FBAA092752F79C61E0773A60B46DBDCE1445437766E401206477', '032024D570F31F6AE4BD30CCED34A8D9BF7E130760993F7E2C563C5279B46382'),
         'NSMenu.subproj_NSSubmenuView': ('52A700C5000042394E6466E0A2F5303134A005FEFE2A45C5BCB4523F50C98191', '0B1CF12CCF0C1749A7C83AAC46435A4971021E008EBA642AACE7395F8799FC20'),
         'NSPopover': ('6A4E0684E120C84D4C8FBA4178AD12B7AE080391C95CF64D01482602EC23DD7F', '8AD1F4C9FB6A223ED5BB0AFE03EEDAB31C4A84E57CD5D186C22340FEAF034722'),
         'NSMenu.subproj_NSMenuItem': ('6AF466A3BA45F039E74D43A527BDD1F0096DDC5055BC2F28B96A2EB6898BAF86', 'ACB04C944DCBEF33CEEB9AB436D913455EE5AFCA23F6614C8AC1070BDBE3D26E'),
         'NSAlert': ('37DB84E5DFB483546AF2C5E255D05782F14E8DAEC32A12E60E0798D31E93902A', 'B52797AEDD8A06C57EBAD7B78AA7CC7390B66C763658C1ED7A93FF50C0FA54B5'),
         'NSPopUpButton': ('0462DB22B39655F88048E46F9C840870251A094E058F57C7CCE0F3A8768B45D7', 'D3BA04182925E212240E058DAC7779AB361D1A18FA5FF39987A359EF14469642'),
         'NSScrollView': ('7D13D32E852C2A45394490538BBFA08F58116C66D4AC0BE8E6D4324C44601F98', 'D1732FB62283B22C3BCED62C77A89A63FAAAEC2CBD1E1CC4A31116D634308713'),
         'NSPasteboard': ('83217FA37FA4996124FD3AF0E90BC98D031B352C9982F93A750F3FDE202DD4EA', '13DA0CF3437C9A5186558D7132D547F52B989EE0ACA061B2B0E7C38943C3403D'),
         'NSThemeFrame': ('4F0AE3C928D5CBCCAB35CFC29EEDC22F42E6C9C308BC5401DDA57475D4F864CE', 'EB8E255E14CD249FD2AB1C90FD96D5BE722756EE3926640F35DB9B18F33F6B39'),'NSTitlebarAccessoryViewController': ('5AAB05427DE48C41C8F112ABAB5BD3831EA94B7E1A1DDB3239CF1F16E32BC333', '29CEDCD65E733C83A543492BAF72D3C500686FF4A8D1198C6AEF80BFFC4778FB'),
         'NSTextField': ('0607F6E0CF8A7EA64624D3B313E4A2AE8A13E4927A9049FFD98C0A7940F7C99D', '299F61BED4B2791129EE881C68BC6FEEB43E8A6BF652E5BA2873CD8492516472'),
         'NSSwitch': ('A23454F2F0ABD38BD5452CDE1395AD4BF718FEC32011DC9A72DF988B38468B22', 'FA50756BDDD37224F237D05D116F966B25A065B1544DB8F26489000F6BC063F7'),
         'NSTabView': ('17D04640BC47BE34E4BD742CAAFD59F8900BCBFBAECA5F2578A2348A60E34969', 'EE881412DD04C20193B62E575A71C1975FB9F4931297F085711379C7467C1106'),
         'NSTextView.subproj_NSTextView': ('A7FC9C7C413EADB05CC755FA44BA72C6149C7FE7C5FED169718C157A0FC9344D', '658E2F3F5F3E171E37B486BCAC3197D87289BE466F7E133454155E5829C2E304'),
         'nib.subproj_NSCustomView': ('A8DAB40D4003B531075CB44363DD5ECBB3571769E637F1FF77FA9D179A718DD1', 'D491FA9A62A5212A5B911F2D28FA7322EBEA103C5DB5CE6367727A6FE5FA2283'),
         'NSViewController': ('7F1874A313B471BC246038CC3ADD1A93F23C004185BE0DA0938858D1264F9E7E', '67F9B0E7A6E4E3A350EBCE7C77EAE3C536220822A21B75E4D5DD709B0AF71E7B'),
         'NSCollectionView_NSCollectionViewItem': ('6F132BFD5248CACE3134A34A28DB26D63836FF80E19AB486529EFB3302300AAD', 'EA1C4FC4890E988E254612448585703BE746B565A3D59BA60A9216B3B5548D2B'), 'NSCollectionViewGridLayout': ('FBA301945E78F86FBF14AB55FDC46D95C2DD9D3D56A28F27817309F33AF3266B', 'B8C9613DA557BC2F8F69DB94F25F66E5B410337A010C6B0E92CA7967AD021140'),
         'NSCollectionView_NSCollectionView': ('4F63305FFA2829A651A883FF1566942EE9C43D21AB3984BE07970915F50D426E', '8E2EB1CB0651C3F075E42F3494CDDE1508F37FAB83C91ADE475FFD871ECA316F'),
         'NSScreen': ('96DDD8DB8A2105E0A74FED78A250978105BB9CBE71D050729EBE3B20C0711C2E', 'B0B74C359E7F48FD7A75070B08C4DF2CAC28ED3BDC9817977ED8F6B5638AF2E6'),
         'NSColor.subproj_NSColor_catalog': ('C4B652F416D9EBF522A95F71EA66685B77A18A147E5D3DB1E1EB80BAF23512D6', 'D1D6401BB71D15927A199258E8AFEEC4E9E2920BD6DD7BF0C971D716DB85209A'),
         'NSPathCell': ('78AA6F2017345BBA0C64A69ACE35CFC35A64CA7A61E85154D3543472A98AB645', '1E5E2493817A6BAF33446B6EC91A0A81FD5ABD83038D7CD3A85FA86BAC08AA27'),
         'NSBrowser': ('A7605FDD861B62122A2AC30B2C8CB96BF528BA5D88B65EA197D5AF4D08A2C0F8', '61B11C82147CCD83F3F305F850B655CE89B0982168609386FD273C86BDB1CAD7'),
         'NSBrowserCell': ('A3C429A364130C50E096EB5FE9AF54EEDC4EC1CD2440C02DEDA2CBABE51ABDB6', '66D1BE11F3B30CFE3BF568658C7CD942C0E1017693312842FCAC480D2A3CEA6B'),
         'NSMatrix': ('F57083EE33AAD3890AE4CA8E263B1AD7D92CB25E8ECF5CF82B0BA4F8B058FDAF', '71C2C40B6AB439E5A0E648779ACAAEEBF1A93B833929F5B4251A67F96A47723D'),
         'NSPathComponentCell': ('E54F17A044E64A9F70BA0A126B05BFE900F869981EF9C4BFF583B2BC09E6C7E7', '8EC03457E611CCF708FE90C968F19FCD579EB85DBCD623BCAF37B9982007C028'),
         'NSMutableAttributedString': ('2D44DC661192A33AD9B6C7946030C492325BC80C7E3E9D04E4F732079D27DAC2', 'A4158D105B2791B08BF1DFF8C99AF3DCFC60CBAEF5E94A9C86CAD49582F53085'),
         'NSTokenField': ('7424B3C3CAA6A705283694B0E9BB9B476E059C35AE7E165FCEF8F81C43FA5D61', '3F437F60A0D67FCBA2A619D7CCA078A9E3F5257BCA2E0DCEDB72BAF139F069E7'),
         'NSTokenFieldCell': ('2036D90E3AF86FFCD1C68F409C505A0198859D3D199DCE82C7CE49199F609C8E', 'B312C6E0CC5D54261D44AEAF7C90822F035B6886E323D12E33A945FFF9A0804C'),
         'NSTabViewItem': ('B0BB3F9BDAEC611F0D779389E126A3E1A9311F98489E604CF664223803C104C9', '4AFC1E8A0F15F9257B0DE5F88D95451BB236CBD765CF7F9EA917EB04557E6F77'),
         'NSStackView': ('530F8BBE0DE24AC98D51C98341DFC2C24D0D009D69C9B296856EE60C6A22F577', 'F32976620C0BD0958219494C403D0063F4FEE331DF6A0F5C47A8043BFC0337CF'),
         'NSImage': ('E1DE9CD3EF657FA5D6EBC236A643529FA8857D3DA88AC6A93679D8C55AD5C33C', 'ED1FBA063CD7D3DA479676EDEF9ED0E3DE09AFBD4B10E864816F4B44390D7093'),
         'NSOutlineView': ('D9C3A73885B1BC0C103650352D0E64DC99270DA51D36A14E741AB98716A26100', 'FC9631CC387FCBF5D1816BF095290F251494B71DF8DF8A682BC101D3CA46B89D'),
         'NSKeyValueBinding_NSMultipleValueBinder': ('78CD5BD497ABD5BCEEDD46B6969412FCF477A7A522F106C28E35A259433B6165', 'A9C097696D81BD33922B912A6585885432AA32E1A0107E264E08EF3A8C0605D9'),
         'NSColor.subproj_NSColor': ('856124EABAC387C250C65E19EC906AF41BC4DBA9860736DD975CE2EED1D88BF8', '5C323966D8FB1747A5E872AEF8DA532D54B3240E5963E3B4F9BDB29E97756E81'),
         'NSTableRowView': ('C7391E96EB3DF719B8EEFB82EFBFD0F12F6CF4B386C5BF47347ACC16D41E2143', 'CA34F50249E59760E447984498026EE379A6107954DB726C61A71F47B68E507C'),
         'nib.subproj_NSNibOutletConnector': ('98F1FA60E5ABDC09E15229AC542624D54C4570EB96C0F86F3280402A9FFAFD56', 'D76278DFE3957FDD474D47F019420C805769EB7ACAD4E848B1CB1A78622D56C0'),
         'NSTextFieldCell': ('73C0F0DF8352BE94E8DB5DD1AF5B37EED1285D1CD88629C4B688597F78CC6F50', '85B67171EF2D5C1723E60FD0890173E2CEDD0B000A4506976EC57445A811A23A'),
         'NSToolbar.subproj_NSToolbarItem': ('C3E6976092202EEAD5D1F4B21EB7E5744560D6AA52916EB7E898CFDF17DB3938', '9C8955791F1FEEB0DD8CDBB473194989C75871B5CE9926659117A2A5A054EA8E'),
         'NSToolbar.subproj_NSToolbarItemView': ('D165BF7CC3D54E05385C074BED523DF82F1C6F6159691DCA6857DB0D282EECB9', '87D36DD2C2C2AB2E41766DAA5F7F81A8EF6289260739F93E2E79C8D514F3DA14'),
         'NSGridView': ('F3E314D7E317E1D168E361B7AD86A8EBD9444F3F5F77C938960B9094703B4214', 'AFF31F862A30417E18E9FC96D4BF0D1C774D5CFA22708AA9B895DFF5FB6ED239'),
         'NSKeyValueBinding_NSKVOBinder': ('A208B93C6B014DC3FF1B355E2EC47BD607EB1648F8D12752F2CEDDB2F9BC2979', 'F9511DC11C6A07145B7EB95F470289029DC80023532CB50889CB63E2324F98B2'),
         'NSToolTipWindow': ('5153CA7B4CD53AC6FBB5D583650A3F61C61EB8E9BE05E5A441619F54B140B033', '9FCB38FA16862CA3C2AD1B9350E970D95768F51EC593C1200E5851764209B5A7'),
         'NSPopUpView': ('6862960B57AC57363022102AED622CBB674473C9B79D1EFD039325E7B7646DC0', '0889744AFE8C68D303BE2928B43934E3DD7B8A6FDF61D150389913AD5CC8D947'),
         'NSSliderCell': ('D22C131EB24456E610FE55DCB7E1D7DFB8F4C9CC070853B302DA45B0173F37C5', '769AF9B3057210803D96C224DE011D24DF5F0724A89F1030974AE422D8346FA9'),
         'NSDatePickerCell': ('9C3962ABB3105336EDED1B00F6B4B9B582D27A7C36EAE3ED526D96A13E210F8D', '85F15E41C28C0A1FEE2F42546663F788EC074E286E18F01E7F0023D7A5E0D854'),
         'NSSegmentedControl_NSSegmentedCell': ('F8C53BA28F1AB0DCBA9590828CD22D82E18F7D48DE1865313D9542AD00E26341', '11E971A39BF642242ABA90121455F6EC571319C525966E870888407D02725815'),
         'NSColorSpace': ('2BDF5C101FB993A1211F27FA91358666C40D6D8A6693CB6DCB7647E08928AACD',
                           '0E476DECD60AAD4063B42DADC242EF38197DE1158434C83CC236952FF1F31949'),
         'NSImageSymbolGlyphs': ('46846A47E917E7B503C5C2052590DF72E9351722A4D0130043F00F2A9FB82CFA',
                                 '217E54002F6F5D108EE77C20B42EA5B006C85EC008F0875EBDC85E6564304F6A'),
         'DarlingDisplay': ('8EBBF6AC494907A63A05B200558E4D24F384AE2A6BAE62AC35CC9CA2DEC68FE5',
                            '9127D0AEE12D11BE4192177958EFC8ADCE38FD1B3D9E96083273C3FE64D77269'),
         'NSView': ('0CC0617E98B8B9C23BA0F017B2A04BECDDE142B38AF68DD833D0C3230A186C20',
                    '32D07AA273CFDB675FF0AEF518DE702F83A9CCCC0E2334FAEFD96E1BCE2B295E'),
         'NSStringDrawer': ('F91C8105B040FB35DB25AD050EE3D5F7B0CAA5E86D716C152C7E86C8DACF6A39', '1CB912E1CEA0CB1597A842F0B8D1C5090D4669446B007290D8E0703950213583'),
         'NSWindow': ('75190B7B60CF052F551B9512A30C8DB7A4A8455CDAEA2D4E9EE12BBE3E838F29', 'B4728D31291DCCF3D36B40A741A8D694D58AA9C538FD205DC7DB8AEDC43EFA0D'),
         'NSCell': ('422E4913DCCE320B79CFC665C8956A003B3178B8F1E942CCB91E4B4AD4CF27CA', '1A440DE1B362373539B0D795DE119DF57932924984EA4681ED224FF551185EBD'),
         'NSAnimation_NSAnimatorProxy': ('B740FFD703B28DE4984438B7179F36F651052DB5B4794CC0F3C432457A094C18', '9A428ED34A827CE18055F08C881F12BBBF00E4E59A54AF649AA331DCEE28068A'),
         'NSControl': ('27A54DAF05EF8E397F93CFD419EB2D77641CDD915F4F317B385DCCEBD493BD3A', '4753B877ECDD4DA3C7BA41C4FAE49F354D70A74EDB7BCCD1A01674E4A8AAE2F7'),
         'NSWindowController': ('91F01BED9C03634F01DBDC06A103F0544C1796FA821B1ACB6083D0C240CBA906', '449543B39E31C13AB39DC891D04738D35DFEED3E8525C54B3C025A385DBCBFD5'),
         'NSScroller': ('33C52C96C85B15BC51B89FA811306CC6CBAB54A42C69C27422051E6D0446AB6A', 'BA8D02C074921AB6E5B6D6D26718545C17B920A63319F894C9E8C954E9D64BFE'),
         'NSClipView': ('1D49D3602C6C0026B5CCD0B84B0F701C2064E43D2B84E2634EE54968DE2F57E8', '490F369C6A5E996452E717BC78D6168A7961E48B3287B754D8EF7DBC0BB42ABE'),
         'DarlingLayout': ('2B7C4D02B550ED21EB4919A2219D56B384E0292BDF77670B135568622B594158', '280666B6A1597A0F4F462076EA482170FABBF0486E94801BBABF4D9902B7F4E8'),
         'NSTableView': ('EDCB7862F58B877710C485CC1E32E6F306C227AF5492F89E766DAF44F34A7F02',
                         'F0FDF10FF2EC94D006A85004BD9AAF0EEC15831F5D6B40D0BBE8F260D9309467'),
         'NSPopUpButtonCell': ('6D3E2F21C93F912F8A4113242A05A4B364767B9D73A168D82A4DB2AA1C7C04E6',
                               'D858DE8C28125668C950BF0E029E19D3C909409D7376F1F7430549D4BE1A2F82'),
         'NSButtonCell': ('5EDF4F2FDBC64A22CA0406142108CA90D3469C50B93B85285D13646B2661E65A',
                          'B01640FD8E52D8ACB71D8A95B2D9EE4927708A59EB1BE1721A433F46E8E9EE3F'),
         'NSSplitView': ('054F272D13B2C1ABB6085793E207663366E2A3A0C17AE5F10669DC178F34D151',
                         'E7B9C5B4FDBDB83F15877187E0D2CDE87B180490D5DDCBCE6B64867A7BFC9473'),
         'NSSVGRenderer': ('B5A3F8BEF39A5D5B099FAE5774956D1C4F10EAE34ED83E3860D3FFAE6279C439',
                           'F9C5BD0AED6F256ABDB7B67A51BD5A08D549C1B3B84EA178B7BF481B95DDA4CC'),
         'NSAssetCatalog': ('49C95A95F774406351A4A1C4DAA08494A9A460C623A207D61EF150A7A9F1C936',
                            'B26559666637CB848E1E76FC315E7ADE6963700B5D6D7DA77F6FE1BD91501ACA'),
         'NSInterfacePart_NSGraphicsStyle': ('2F0749BBDF606E3A511F16466C34180816A51B22629B9F78F5E04D926E323EBE',
                                             '54277CF31A6B124B1C4E558AD8DC1945DFA70603CE364B8AF7D2D5D8B6EA5591'),
         'lb_cell_extra': ('2BB11BE56FDECA8D1579569ACE3CA8F0610F67B73A2034C43630F4F815D8CF27',
                           'D68A8F81A5E95C32ECCFF8628D8F41A42F1988191FC3F96F53EA177285447A99'),
         'NSGestureRecognizer': ('03BB6168936C028B2453FB529032FCDA2958997C99FB1B9A80097FC2F264D7D8', 'DDD86E0AD9E1C92DB07360885CDA045D636E041F75EED63A3AB1FCF3630DA1EC'),
         'NSPressGestureRecognizer': ('3D0FBE91E9ED51713CDC1E7A362901515CDD77CD226A1A2E4FE8F35C38FDD2DB',
                                      '1DE828AA96E81A5B217B486B1C372D6CF1B57FE77BD08AB459223A0B57E2D603'),
         'Win32.backend_Win32Display': ('9927DD880CF4E40455DB8BDAFCF1B3AB0A4150C9F3002887D9EF0D5BDD0E35BF',
                                        'ECAF7B90E185EB059F48F64F8723982199C57684C70C40E436C0CAB8EA17B552')}
# Units whose object in the base link is not the one of appkit-build: their directory and extra compile flags
# (the base NSView.o is R519's edge-clear-v2 build, compiled as R521 did).
ORIGINS = {'NSView': (work / 'r519/conservative-scanline-damage/edge-clear-v2', ['-DDYLD_MACOSX_VERSION_10_15=0x000a0f00']),
           'NSPopUpButtonCell': (work / 'r523/public-popup-title-contract/candidate', []),
           # the base Win32 backend object is R507's z-order build (zig cc of darling/backend/Win32Display.m)
           'Win32.backend_Win32Display': (work / 'r507/zorder', ['-iquote', None, '-Duint8=uint8_t']),
           # R507's gesture recognizers: source in r507/gestures, the linked object is its v4 build
           'NSGestureRecognizer': (work / 'r507/gestures', []),
           'NSPressGestureRecognizer': (work / 'r507/gestures', [])}
ORIGINS['NSWindow'] = (work / 'r519/public-lifecycle-next/candidate', [])   # R519's lifecycle build
for _unit in ('NSToolbar.subproj_NSToolbarItem', 'NSToolbar.subproj_NSToolbarItemView'): ORIGINS[_unit] = (None, ['-fmacro-prefix-map=NSToolbar.subproj\\=NSToolbar.subproj/'])
ORIGINS['NSSegmentedControl_NSSegmentedCell'] = (None, ['-fmacro-prefix-map=NSSegmentedControl\\=NSSegmentedControl/'])   # (its assertions name the file)
ORIGINS['NSCollectionView_NSCollectionViewItem'] = ORIGINS['NSCollectionView_NSCollectionView'] = (None, ['-fmacro-prefix-map=NSCollectionView\\=NSCollectionView/'])
ORIGINS['NSColor.subproj_NSColor'] = (work / 'r519/public-color-lifecycle-next/v2', ['-fmacro-prefix-map=' + str(work / 'r519/public-color-lifecycle-next/v2') + '\\=NSColor.subproj/'])   # R519's colour build
ORIGINS['NSTextView.subproj_NSTextView'] = (None, ['-fmacro-prefix-map=NSTextView.subproj\\=NSTextView.subproj/'])   # only its path in asserts
ORIGINS['NSMenu.subproj_NSMenuView'] = (None, ['-fmacro-prefix-map=NSMenu.subproj\\=NSMenu.subproj/'])   # (its assertions name the file)
ORIGINS['NSMenu.subproj_NSSubmenuView'] = (None, ['-fmacro-prefix-map=NSMenu.subproj\\=NSMenu.subproj/'])
ORIGINS['NSSliderCell'] = (work / 'r519/public-circular-slider-contract/candidate', [])   # R519's circular tick marks
ORIGINS['NSCell'] = (work / 'r522/cell-action-probe/candidate', [])
ORIGINS['NSControl'] = (work / 'r522/cell-action-probe/candidate', [])
ORIGINS['NSButtonCell'] = (work / 'r522/cell-action-probe/candidate', [])   # R522's cell action build
ORIGINS['NSStringDrawer'] = (work / 'r520/public-text-layout-next/candidate', [])   # R520's text layout build
OBJECT_DIRS = {'NSPressGestureRecognizer': work / 'r507/gestures/v4', 'NSGestureRecognizer': work / 'r507/gestures/v4'}
# Units whose source file is named differently from their object
SOURCE_NAMES = {'NSMenu.subproj_NSSubmenuView': 'NSSubmenuView', 'NSMenu.subproj_NSMenuView': 'NSMenuView', 'NSMenu.subproj_NSMenuWindow': 'NSMenuWindow', 'NSMenu.subproj_NSMenuItem': 'NSMenuItem', 'NSTextView.subproj_NSTextView': 'NSTextView', 'nib.subproj_NSCustomView': 'NSCustomView', 'NSCollectionView_NSCollectionViewItem': 'NSCollectionViewItem', 'NSCollectionView_NSCollectionView': 'NSCollectionView', 'NSColor.subproj_NSColor_catalog': 'NSColor_catalog', 'NSKeyValueBinding_NSMultipleValueBinder': 'NSMultipleValueBinder', 'NSColor.subproj_NSColor': 'NSColor', 'nib.subproj_NSNibOutletConnector': 'NSNibOutletConnector', 'NSToolbar.subproj_NSToolbarItem': 'NSToolbarItem', 'NSToolbar.subproj_NSToolbarItemView': 'NSToolbarItemView', 'NSKeyValueBinding_NSKVOBinder': 'NSKVOBinder', 'NSSegmentedControl_NSSegmentedCell': 'NSSegmentedCell', 'NSAnimation_NSAnimatorProxy': 'NSAnimatorProxy', 'Win32.backend_Win32Display': 'Win32Display', 'NSInterfacePart_NSGraphicsStyle': 'NSGraphicsStyle'}
# Units whose source lies in a directory of the AppKit tree (compiled from there by its relative name)
SUBDIRS = {'NSMenu.subproj_NSSubmenuView': 'NSMenu.subproj', 'NSMenu.subproj_NSMenuView': 'NSMenu.subproj', 'NSMenu.subproj_NSMenuWindow': 'NSMenu.subproj', 'NSMenu.subproj_NSMenuItem': 'NSMenu.subproj', 'NSTextView.subproj_NSTextView': 'NSTextView.subproj', 'nib.subproj_NSCustomView': 'nib.subproj', 'NSCollectionView_NSCollectionViewItem': 'NSCollectionView', 'NSCollectionView_NSCollectionView': 'NSCollectionView', 'NSColor.subproj_NSColor_catalog': 'NSColor.subproj', 'NSKeyValueBinding_NSMultipleValueBinder': 'NSKeyValueBinding', 'NSColor.subproj_NSColor': 'NSColor.subproj', 'nib.subproj_NSNibOutletConnector': 'nib.subproj', 'NSToolbar.subproj_NSToolbarItem': 'NSToolbar.subproj', 'NSToolbar.subproj_NSToolbarItemView': 'NSToolbar.subproj', 'NSKeyValueBinding_NSKVOBinder': 'NSKeyValueBinding', 'NSSegmentedControl_NSSegmentedCell': 'NSSegmentedControl', 'NSAnimation_NSAnimatorProxy': 'NSAnimation', 'NSInterfacePart_NSGraphicsStyle': 'NSInterfacePart'}
# R523 compiled its pop-up button cell with its own directory mapped to "."
PREFIX_MAPPED = {'NSCell', 'NSPopUpButtonCell', 'NSButtonCell', 'NSControl'}
# Units in Objective-C++ (the recipe's own compile command)
CXX = {'DarlingLayout'}
def compile_cxx(zig, flags, source, output, cwd):
    if Path(output).exists(): raise FileExistsError(output)
    subprocess.run([zig, 'c++', *flags, '-x', 'objective-c++', '-std=gnu++17', '-c', source, '-o', output], cwd=cwd, check=True)
out = here / 'AppKit'
spec = importlib.util.spec_from_file_location('helpers', work / 'r519/public-periodic-tracking/candidate/build_candidate.py')
helpers = importlib.util.module_from_spec(spec); spec.loader.exec_module(helpers)
sha = helpers.sha
# methods the R533 pop-up button cell adds (NSMenuItemCell drawing steps); nothing else may change in the ObjC metadata
NEW_METHODS = ['+[NSImage _lbHasSystemSymbol:]', '-[NSTextView wantsNotificationForMarkedText]', '-[NSTextView setWantsNotificationForMarkedText:]', '+[NSSegmentedCell prefersTrackingUntilMouseUp]', '-[NSScroller _lbRunsAcross:]', '-[NSTabView intrinsicContentSize]', '+[NSColor containerBorderColor]', '-[NSPopUpButtonCell dismissPopUp]', '-[NSPopUpButtonCell attachPopUpWithFrame:inView:]', '-[NSClipView setBoundsOrigin:]', '-[NSToolbarItemView _lbConstraintsInsideChanged]', '-[NSToolbarItemView updateConstraintsForSubtreeIfNeeded]', '-[NSTableView _lbColumnsGrow]', '-[NSTableView _lbAutoresizedColumns]', '-[NSOutlineView _spacedFrameOfCellAtColumn:row:]', '-[NSOutlineView rowAtPoint:]', '-[NSOutlineView rowsInRect:]', '-[NSOutlineView rectOfRow:]', '-[NSButtonCell nextState]', '-[NSStringDrawer_Engine lbDrawInRect:]', '-[NSWindow(NSWindowTitlebarAccessories) _lbLayoutTitlebarAccessories]', '-[NSWindow(NSWindowTitlebarAccessories) _lbTitlebarAccessoryHeight]', '-[NSWindow(NSWindowTitlebarAccessories) _lbPlaceTitlebarAccessories]', '-[NSTextField textView:doCommandBySelector:]', '-[NSCollectionView _usesItemPrototype]', '-[NSCollectionView _showContentAgain]', '-[NSCollectionView itemAtIndex:]', '-[NSCollectionViewGridLayout collectionViewContentSize]', '-[NSCollectionViewGridLayout layoutAttributesForElementsInRect:]', '-[NSCollectionViewGridLayout layoutAttributesForItemAtIndexPath:]', '-[NSCollectionViewGridLayout shouldInvalidateLayoutForBoundsChange:]', '-[NSScreen displayLinkWithTarget:selector:]', '-[NSImageSymbolConfiguration _lbColorForSymbolNamed:]', '-[NSOutlineView _indentationForRow:withLevel:isSourceListGroupRow:]', '-[NSOutlineView _lbIndentationOfRow:]', '-[NSGraphicsStyle(NSTabViewAqua) _lbFluent]', '-[NSPathCell _lbHidesCell:]', '-[NSPathCell font]', '-[NSTokenField _lbTokens]', '-[NSTokenField _lbNameOf:]', '-[NSTokenField _lbIsPlain:]', '-[NSTokenField _lbTokenAttributes:]', '-[NSTokenField _lbCaret]', '-[NSTokenField _lbChosen]', '-[NSTokenField _lbCaret:chosen:typed:]', '-[NSTokenField _lbPlacesIn:]', '-[NSTokenField _lbDrawToken:in:chosen:]', '-[NSTokenField _lbDrawTokensInRect:]', '-[NSTokenField _lbTake:caret:]', '-[NSTokenField _lbInsert:at:]', '-[NSTokenField _lbFinishTyping]', '-[NSTokenField _lbPlaceAt:token:]', '-[NSTokenField acceptsFirstResponder]', '-[NSTokenField becomeFirstResponder]', '-[NSTokenField resignFirstResponder]', '-[NSTokenField mouseDown:]', '-[NSTokenField keyDown:]', '-[NSTokenFieldCell drawInteriorWithFrame:inView:]', '-[NSClipView wantsUpdateLayer]', '-[NSClipView updateLayer]', '-[NSTableView _lbTileOnceResized]', '-[NSView(NSViewLayoutState) _lbLayoutSubtree]', '-[_NSMultipleValueBinder _beginObservingRowObject:]', '-[_NSMultipleValueBinder _observeRowObject:]', '+[NSView _lbResizesLive]', '-[Win32Window lb_dropBackingParts]', '-[Win32Window lb_surfaceInPlaceWidth:height:colorSpace:]', '-[Win32Window lb_keepBackingForSize:]', '-[Win32Window lb_sendBackingParts:damage:fresh:]', '-[Win32DrawingContext _lbTellsWhatIsLost]', '-[Win32DrawingContext showGlyphs:advances:count:]', '-[Win32DrawingContext copyBitsInRect:toPoint:gState:]', '-[Win32DrawingContext drawShading:]', '-[Win32DrawingContext drawImage:inRect:]', '-[Win32DrawingContext drawLayer:inRect:]', '-[Win32DrawingContext beginTransparencyLayerWithInfo:]', '-[Win32DrawingContext endTransparencyLayer]', '-[Win32DrawingContext _fastClearUserRect:]', '-[NSStackView _presentSizeOfEntry:]', '-[NSStackView _sizeOfEntry:natural:intrinsic:]', '+[NSWindow _lbShowTrees]', '-[NSTableView _leavesSelectionToRowView:]', '-[NSTableView _autoresizeColumnsBy:]', '-[NSStackView firstBaselineOffsetFromTop]', '-[NSStackView lastBaselineOffsetFromBottom]', '-[NSButtonCell _bezelIsFrame]', '-[NSGridView _hugContent]', '-[NSGridView setContentHuggingPriority:forOrientation:]', '-[NSGridView replaceSubview:with:]', '-[NSAssetCatalog _imageMadeNamed:]', '-[NSViewScaledLayerContext _lbClipLetsThrough:]', '-[Win32Window lb_tellWhatItTakes]', '-[NSWindow _lbCursorRectsMovedInView:]', '-[NSWindow _lbAskForMovedCursorRects]', '+[NSWindow _lbDisplayAndShowAll]', '-[NSWindow _askForCursor:]', '-[NSWindow _followPointer]', '-[NSWindow _areaTellsOfMotion:]', '-[Win32Display cursorWithName:]', '-[Win32Display cursorWithImage:hotSpot:]', '-[Win32Display setCursor:]', '-[NSWindow _followOwnTitle]', '+[NSViewScaledLayerContext _lbTellWhatIsLost:copied:]', '-[NSViewScaledLayerContext _lbPixelsChanged]', '-[NSViewScaledLayerContext drawPath:]', '-[NSViewScaledLayerContext showGlyphs:advances:count:]', '-[NSViewScaledLayerContext copyBitsInRect:toPoint:gState:]', '-[NSViewScaledLayerContext drawShading:]', '-[NSViewScaledLayerContext drawImage:inRect:]', '-[NSViewScaledLayerContext drawLayer:inRect:]', '-[NSViewScaledLayerContext beginTransparencyLayerWithInfo:]', '-[NSViewScaledLayerContext endTransparencyLayer]', '-[NSPopUpButtonCell drawInteriorWithFrame:inView:]', '-[NSPopUpButtonCell drawImageWithFrame:inView:]', '-[NSPopUpButtonCell drawTitleWithFrame:inView:]', '-[NSPopUpButtonCell _lbMenuDidAddItem:]', '-[NSPopUpButtonCell _lbSynchronizeTitleAndSelectedItem]', '-[NSView actionForLayer:forKey:]', '+[NSWindow _lbWindowsDrag:of:over:at:]']
NEW_IMPORTS = {'_lbws_menu_image', '_lbws_menu_search', '_lbws_menu_search_text', '_lbws_menu_popup_more', '_lbws_menu_destroy', '_objc_initWeakOrNil', '_objc_loadWeak', '_objc_destroyWeak', '_dispatch_apply', '_dispatch_get_global_queue', '__dyld_image_count', '__dyld_get_image_name', '_strstr', '_CATransform3DIsIdentity', '_CGBitmapContextGetColorSpace', '_ivar_getOffset', '_class_getInstanceVariable', '_kCFTypeSetCallBacks', '_CGRectGetMidX', '_CGRectGetMidY', '_NSUndefinedKeyException', '_OBJC_IVAR_$_O2Context_builtin._clipMask', '_O2SurfaceGetPixelBytes', '_O2SurfaceGetBytesPerRow', '_O2SurfaceGetWidth', '_lbws_window_takes', '_CGContextGetClipBoundingBox', '_memcmp', '_O2ContextCurrentGState', '_O2GStatePointSize', '_O2ContextGetTextRenderingMatrix', '_lbws_window_sizing', '_CFSetGetCount', '_CFSetGetValues', '_pthread_mutex_lock', '_pthread_mutex_unlock', '_CGRectEqualToRect', '_CGAffineTransformEqualToTransform', '_CGPointEqualToPoint', '_CFSetContainsValue', '_CFSetRemoveValue', '_CFSetAddValue', '_CFSetCreateMutable', '_CFRunLoopGetMain', '_lbws_cursor_named', '_lbws_cursor_image', '_lbws_cursor_set', '_CGContextFlush', '_lround', '_CACurrentMediaTime', '_CFDataCreate', '_CFRunLoopAddTimer', '_CFRunLoopTimerCreate', '_CFRunLoopTimerInvalidate', '_CGRectContainsRect', '_FcConfigGetFonts', '_dispatch_once', '_objc_registerClassPair', '_dispatch_after', '_dispatch_time', '__dispatch_main_q', '_sel_getName', '_CTLineGetOffsetForStringIndex', '_CTLineGetTypographicBounds', '_class_addMethod', '_class_getName', '_class_getSuperclass', '_objc_allocateClassPair', '_objc_getClass',
               '_objc_registerClassPair', '_object_getClass', '_FcConfigGetFonts', '_class_getMethodImplementation', '_object_getClassName', '_CACurrentMediaTime', '_dladdr', '_CFDataCreate', '_CFRunLoopAddTimer', '_CGRectContainsRect', '_CFRunLoopTimerCreate', '_CFRunLoopTimerInvalidate', '_class_getInstanceMethod', '_method_setImplementation', '_object_setClass', '_snprintf', '_strncmp'}


def delta(old, new):
    return {'baseline': len(old), 'candidate': len(new), 'removed': sorted(old - new), 'added': sorted(new - old)}


def main():
    assert sha(base / 'AppKit').upper() == 'EDA6C327893D4491A132C2E5E760824A0875FA094F62B72FDBCB4442624A858A'
    link = (base / 'link.rsp').read_text(encoding='utf-8')
    original_order = helpers.inputs_for(link)
    inputs = helpers.inputs_hashes(link)
    assert len(original_order) == len(inputs) == 417
    for key, name in [('ZIG_GLOBAL_CACHE_DIR', 'gc'), ('ZIG_LOCAL_CACHE_DIR', 'lc'), ('TEMP', 'tmp'), ('TMP', 'tmp')]:
        (here / name).mkdir(exist_ok=True); os.environ[key] = str(here / name)
    sys.path.insert(0, str(work / 'r507/gestures'))
    from objc_cc1 import compile_objc
    recipe = (project / 'scripts/build_appkit_windows.py').read_text(encoding='utf-8')
    scope = globals().copy()
    exec(recipe[recipe.index("flags = ['-target'"):recipe.index("text = re.sub('#")], scope)
    report = {'baseline': sha(base / 'AppKit'), 'link_inputs': 417, 'units': {}}
    expected_changes = []
    for unit, (source_digest, object_digest) in UNITS.items():
        suffix = '.mm' if unit in CXX else '.m'
        compile_unit = compile_cxx if unit in CXX else compile_objc
        origin, extra = ORIGINS.get(unit, (None, []))
        extra = [str(ak / 'Win32.backend') if x is None else x for x in extra]
        source_name = SOURCE_NAMES.get(unit, unit)
        original_source = (origin or ak / SUBDIRS.get(unit, '.')) / (source_name + suffix)
        if unit in SUBDIRS:
            extra = extra + ['-iquote', str(ak / SUBDIRS[unit])]
        original_object = (OBJECT_DIRS.get(unit, origin) / (unit + '.o')) if origin else root / 'objects' / (unit + '.o')
        new_source, new_object = here / (source_name + suffix), here / (unit + '.o')
        reference_object = here / (unit + '-reference-recompile.o')
        assert sha(original_source).upper() == source_digest and sha(original_object).upper() == object_digest, unit
        patch = here / (unit + '.patch')
        patch.write_text(''.join(difflib.unified_diff(original_source.read_text(encoding='utf-8').splitlines(True),
                                                    new_source.read_text(encoding='utf-8').splitlines(True),
                                                    'a/' + source_name + '.m', 'b/' + source_name + '.m')), encoding='utf-8', newline='\n')
        if not reference_object.exists():
            mapped = ['-fmacro-prefix-map=' + str(origin) + '=.'] if unit in PREFIX_MAPPED else []
            compile_unit(zig, scope['flags'] + extra + mapped, original_source if origin else original_source.relative_to(ak), reference_object, ak)
        assert sha(reference_object) == sha(original_object), unit + ': original object reproduction must be byte-exact'
        if new_object.exists():
            new_object.replace(new_object.with_suffix('.o.old'))
        compile_unit(zig, scope['flags'] + extra + ['-fmacro-prefix-map=' + str(new_source.parent) + '=.'], new_source, new_object, ak)
        link = helpers.replace_once(link, original_object.as_posix(), new_object.as_posix())
        del inputs[helpers.rel(original_object)]
        inputs[helpers.rel(new_object)] = sha(new_object)
        expected_changes.append(original_order.index(original_object.as_posix()))
        report['units'][unit] = {'old_source': sha(original_source), 'old_object': sha(original_object),
                                 'unchanged_reference_recompile': sha(reference_object), 'source': sha(new_source),
                                 'new_object': sha(new_object), 'patch': sha(patch)}
        old_meta = helpers.command('llvm-objdump', '--macho', '--objc-meta-data', original_object)
        new_meta = helpers.command('llvm-objdump', '--macho', '--objc-meta-data', new_object)
        for pattern in (r'^\s*instance(?:Start|Size) \d+',
                        r'offset (_OBJC_IVAR_\$_\S+) (\d+)\s+name \S+ (\w+)\s+type \S+ (\S+)\s+alignment (\d+)\s+size (\d+)'):
            assert re.findall(pattern, old_meta, re.M) == re.findall(pattern, new_meta, re.M), unit
    link = helpers.replace_once(link, (base / 'AppKit').as_posix(), out.as_posix())
    order = helpers.inputs_for(link)
    assert len(order) == len(inputs) == 417 and helpers.inputs_hashes(link) == inputs
    changed = [i for i, pair in enumerate(zip(original_order, order)) if pair[0] != pair[1]]
    assert changed == sorted(expected_changes), changed
    (here / 'inputs.rsp').write_text(' '.join('"' + a + '"' for a in order), encoding='utf-8')
    (here / 'link.rsp').write_text(link, encoding='utf-8', newline='\n')
    subprocess.run([zig, 'build-lib', '-target', 'x86_64-macos.13.0', '-dynamic', '-fno-compiler-rt', '-fno-ubsan-rt',
                    '-O', 'ReleaseFast', '-lc', '-j1', '-fallow-shlib-undefined', '-femit-bin=' + str(out),
                    '-install_name', '/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit',
                    '@' + str(here / 'inputs.rsp')], cwd=here, check=True)
    fix = (project / 'scripts/coclink.sh').read_text(encoding='utf-8').split("<<'PY'\n")[1].split('\nPY')[0]
    ui = (project / 'darling/backend/relink_ui.sh').read_text(encoding='utf-8')
    subprocess.run([sys.executable, '-B', '-', out, '/usr/lib/swift/libswiftAppKit.dylib',
                    *re.findall('LB_REEXPORT="([^"]+)"', ui)[-1].split()], input=fix.encode(), cwd=here, check=True)
    report['candidate'] = sha(out); report['changed_input_indices'] = changed
    old, new = helpers.names(base / 'AppKit', '-gU'), helpers.names(out, '-gU')
    assert old == new, delta(old, new); report['exports'] = delta(old, new)
    old, new = helpers.names(base / 'AppKit', '-gu'), helpers.names(out, '-gu')
    assert new - old <= NEW_IMPORTS and not old - new, (new - old - NEW_IMPORTS, old - new); report['imports'] = delta(old, new)
    old, new = helpers.objc(base / 'AppKit'), helpers.objc(out)
    assert new - old <= {*NEW_METHODS, '_OBJC_IVAR_$_O2Context_builtin._clipMask'} and not old - new, (new - old - set(NEW_METHODS), old - new); report['objc_symbols'] = delta(old, new)
    assert helpers.dependencies(base / 'AppKit') == helpers.dependencies(out)
    old_meta = helpers.command('llvm-objdump', '--macho', '--objc-meta-data', base / 'AppKit')
    new_meta = helpers.command('llvm-objdump', '--macho', '--objc-meta-data', out)
    pattern = r'^\s*imp\s+([+-]\[[^\n]+\])'
    added = Counter(re.findall(pattern, new_meta, re.M)) - Counter(re.findall(pattern, old_meta, re.M))
    removed = Counter(re.findall(pattern, old_meta, re.M)) - Counter(re.findall(pattern, new_meta, re.M))
    # llvm-objdump lists each method of a class as often as an existing one of the same class
    meta_counts = Counter(re.findall(pattern, old_meta, re.M))
    reference = {'NSTextView': '-[NSTextView didChangeText]', 'NSScroller': '-[NSScroller isVertical]', 'NSTabView': '-[NSTabView selectedTabViewItem]', 'NSToolbarItemView': '-[NSToolbarItemView setToolbarItem:]', 'NSStringDrawer_Engine': '-[NSStringDrawer_Engine drawAtPoint:]', 'NSWindow(NSWindowTitlebarAccessories)': '-[NSWindow(NSWindowTitlebarAccessories) titlebarAccessoryViewControllers]', 'NSTextField': '-[NSTextField doCommandBySelector:]', 'NSCollectionView': '-[NSCollectionView itemPrototype]', 'NSCollectionViewGridLayout': '-[NSCollectionViewGridLayout forwardInvocation:]', 'NSScreen': '-[NSScreen backingScaleFactor]', 'NSImageSymbolConfiguration': '-[NSImageSymbolConfiguration _requestedScale]', 'NSOutlineView': '-[NSOutlineView indentationPerLevel]', 'NSGraphicsStyle(NSTabViewAqua)': '-[NSGraphicsStyle(NSTabViewAqua) drawSelectedTabInRect:stripRect:active:]', 'NSPathCell': '-[NSPathCell pathStyle]', 'NSPathComponentCell': '-[NSPathComponentCell URL]', 'NSTokenField': '-[NSTokenField tokenStyle]', 'NSTokenFieldCell': '-[NSTokenFieldCell tokenStyle]', 'NSClipView': '-[NSClipView drawRect:]', '_NSMultipleValueBinder': '-[_NSMultipleValueBinder updateRowValues]', 'Win32DrawingContext': '-[Win32DrawingContext initWithSurface:logicalSize:]', 'NSStackView': '-[NSStackView intrinsicContentSize]', 'NSTableView': '-[NSTableView tile]', 'NSButtonCell': '-[NSButtonCell cellSize]', 'NSGridView': '-[NSGridView updateConstraints]', 'NSAssetCatalog': '-[NSAssetCatalog dataNamed:typeIdentifier:]', 'Win32Window': '-[Win32Window setDelegate:]', 'Win32Display': '-[Win32Display hideCursor]', 'NSWindow': '-[NSWindow displayIfNeeded]', 'NSPopUpButtonCell': '-[NSPopUpButtonCell drawWithFrame:inView:]', 'NSView': '-[NSView makeBackingLayer]', 'NSView(NSViewLayoutState)': '-[NSView(NSViewLayoutState) layout]', 'NSViewScaledLayerContext': '-[NSViewScaledLayerContext initWithSurface:scale:]'}
    expected = Counter({m: meta_counts[reference[m[2:m.index(' ')]]] for m in NEW_METHODS if m[0] == '-'}) # (it does not list a class's + methods; the symbols above have them)
    expected.update({m: added[m] for m in NEW_METHODS if m[0] == '+' and m in added}) # (unless the class had none)
    assert all(expected.values()) and not removed and added == expected, {m: (added[m], expected[m]) for m in {*added, *expected} if added[m] != expected[m] or not expected[m]} | {'removed': removed, 'plus': [(m, n) for m, n in meta_counts.items() if m.startswith('+[NSWindow')][:4]}
    old_counts, new_counts = helpers.counts(base / 'AppKit'), helpers.counts(out)
    assert new_counts == {**old_counts, 'method_imps': old_counts['method_imps'] + sum(expected.values())}, (old_counts, new_counts)
    report['new_methods'] = NEW_METHODS
    # (their order follows the order of use in each unit; the layout unit uses NSLayoutGuide earlier than before)
    old, new = Counter(helpers.class_refs(base / 'AppKit')), Counter(helpers.class_refs(out))
    # NSAnimatorProxy builds the property name of a setter (R536); Win32Display draws pointers (R537); NSControl writes a bound value (R542); NSGraphicsStyle keeps lines of tracks on the main thread only (R548); Win32Display hands drags of Windows to NSWindow, which puts the files on a pasteboard (R552); NSTextFieldCell names keys in the running language (R567); NSGraphicsStyle knows a scroll view by its class (R574) ; Win32Display lets go of the Windows menus of menus that are gone (R581)
    assert new - old == Counter({'_OBJC_CLASS_$_NSMenuWindow': 1, '_OBJC_CLASS_$_NSCharacterSet': 1, '_OBJC_CLASS_$_NSColor': 3, '_OBJC_CLASS_$_NSGraphicsContext': 3, '_OBJC_CLASS_$_NSPopUpButton': 3, '_OBJC_CLASS_$_NSMutableArray': 2, '_OBJC_CLASS_$_NSDictionary': 2, '_OBJC_CLASS_$_NSArray': 2, '_OBJC_CLASS_$_NSMutableString': 2, '_OBJC_CLASS_$_NSFont': 3, '_OBJC_CLASS_$_NSPanel': 2, '_OBJC_CLASS_$_NSButton': 3, '_OBJC_CLASS_$_NSBezierPath': 2, '_OBJC_CLASS_$_NSTokenField': 2, '_OBJC_CLASS_$_NSMutableDictionary': 1, '_OBJC_CLASS_$_NSDate': 1, '_OBJC_CLASS_$_NSEvent': 2, '_OBJC_CLASS_$_NSNumber': 1, '_OBJC_CLASS_$_NSMutableSet': 1, '_OBJC_CLASS_$_NSImage': 1, '_OBJC_CLASS_$_NSButtonCell': 1, '_OBJC_CLASS_$_NSURL': 1, '_OBJC_CLASS_$_NSBundle': 2, '_OBJC_CLASS_$_NSThread': 1, '_OBJC_CLASS_$_NSAutoreleasePool': 1, '_OBJC_CLASS_$_NSKeyedUnarchiver': 1, '_OBJC_CLASS_$_NSScreen': 2, '_OBJC_CLASS_$_NSWindow': 1, '_OBJC_CLASS_$_NSValue': 1, '_OBJC_CLASS_$_NSTextField': 1, '_OBJC_CLASS_$_NSNotificationCenter': 1, '_OBJC_CLASS_$_NSAppearance': 1, '_OBJC_CLASS_$_NSCustomImageRep': 1, '_OBJC_CLASS_$_NSCursor': 1, '_OBJC_CLASS_$_NSPasteboard': 1, '_OBJC_CLASS_$_NSCollectionViewLayout': 1, '_OBJC_CLASS_$_NSIndexPath': 1, '_OBJC_CLASS_$_NSKeyedArchiver': 1, '_OBJC_CLASS_$__NSKVOBinder': 1, '_OBJC_CLASS_$_NSTabView': 1, '_OBJC_CLASS_$_NSResponder': 1, '_OBJC_CLASS_$__NSDisplayLinkTarget': 1, '_OBJC_CLASS_$_NSMutableAttributedString': 1, '_OBJC_CLASS_$_NSScrollView': 1, '_OBJC_CLASS_$_NSPopUpButtonCell': 1}) and old - new == Counter({'_OBJC_CLASS_$_NSDisplay': 1, '_OBJC_CLASS_$_NSGradient': 1, '_OBJC_CLASS_$_NSIndexSet': 1, '_OBJC_CLASS_$_NSBrowserCell': 1}), (old - new, new - old)
    (here / 'manifest.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    print(json.dumps({k: v for k, v in report.items() if k != 'units'}, indent=1))


if __name__ == '__main__':
    main()
