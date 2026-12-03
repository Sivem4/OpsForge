import { Box, Container, CssBaseline, Stack, ThemeProvider, Typography, createTheme } from "@mui/material";
import { IncidentsPanel } from "./features/incidents/IncidentsPanel";
import { OperationsPanel } from "./features/operations/OperationsPanel";

const theme = createTheme({
  palette: {
    primary: { main: "#215b50" },
    background: { default: "#f5f7f6", paper: "#ffffff" },
  },
  typography: { fontFamily: "system-ui, -apple-system, BlinkMacSystemFont, sans-serif" },
  shape: { borderRadius: 8 },
});

export function App() {
  return (
    <ThemeProvider theme={theme}>
      <CssBaseline />
      <Box component="header" sx={{ bgcolor: "#153b35", color: "white", py: 3 }}>
        <Container maxWidth="lg">
          <Typography component="h1" variant="h4" sx={{ fontWeight: 700 }}>OpsForge</Typography>
        </Container>
      </Box>
      <Container component="main" maxWidth="lg" sx={{ py: 4 }}>
        <Stack spacing={4}>
          <OperationsPanel />
          <IncidentsPanel />
        </Stack>
      </Container>
    </ThemeProvider>
  );
}
